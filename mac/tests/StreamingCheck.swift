import AVFoundation
import AppKit
import SwiftUI

// Run explicitly on a disposable Apple silicon Mac. This fixture never needs
// a microphone, a real app, the user's clipboard, writing samples or API keys.
@MainActor enum StreamingCheck {
    private static func verifyPackets() throws -> Bool {
        var preview = StreamingSpeech.PreviewPackets()
        var take = [Float](), observed = [Float]()
        var batches = 0
        for length in [1, 4958, 1, 100, 5019, 1, 750, 10300, 125] {
            let base = take.count
            take += (base..<(base+length)).map { Float($0)/32768 }
            if let batch = try preview.drain(take) {
                guard batch.format.sampleRate == 16_000, batch.format.channelCount == 1,
                      let channel = batch.floatChannelData?[0] else { return false }
                observed += UnsafeBufferPointer(start:channel,count:Int(batch.frameLength))
                batches += 1
            }
            guard observed == Array(take.prefix(preview.sent)),
                  take.count < 4960 ? observed.isEmpty : take.count-observed.count < 5120 else { return false }
        }
        return take.count == 21255 && batches == 3 && take.count - observed.count == 125
    }

    static func run() async -> Bool {
        guard (try? verifyPackets()) == true else { print("FAIL  Preview packet boundary"); return false }
        print("PASS  Preview preserves PCM across partial and multi-hop packets. Final retains the tail.")
        let n = ShortEncoder.shippingFrames
        let capacity = (n-3)*1280
        guard capacity == 78080, ShortEncoder.fits(39119,frames:n), ShortEncoder.fits(capacity,frames:n),
              !ShortEncoder.fits(capacity+1,frames:n), !ShortEncoder.fits(0,frames:n),
              !ShortEncoder.fits(39119,frames:188), !ShortEncoder.fits(16_000*55,frames:n)
        else { print("FAIL  Unsafe short-window routing"); return false }
        print("PASS  One sample beyond",capacity,"cannot select the short model")
        let budget = SpeechModel()
        for (frames,seconds,expected) in [(188,6.62,false),(188,7.687,false),(188,1.0,false),
                                          (188,0.999,true),(64,0.12,false)] {
            budget.observedFinal(frames,seconds:seconds)
            guard SpeechModel.shouldPrimeReply(after:budget.previousLength,
                                                withinBudget:budget.canPredictFull) == expected else {
                print("FAIL  Wrong decision after full-to-short switch")
                return false
            }
        }
        budget.unload()
        print("PASS  Slow full decodes suppress speculative compact switching")
        guard budget.previousLength == nil, !budget.canPredictFull else {
            print("FAIL  Unmeasured first take enabled extra live preparation")
            return false
        }
        budget.observedFinal(64,seconds:0.2)
        guard budget.canPredictFull else { return false }
        budget.unload()
        guard budget.previousLength == nil, !budget.canPredictFull,
              SpeechModel.allowsFullWarmup(after:64,seconds:0.49),
              SpeechModel.allowsFullWarmup(after:188,seconds:0.99),
              !SpeechModel.allowsFullWarmup(after:64,seconds:0.5),
              !SpeechModel.allowsFullWarmup(after:188,seconds:1),
              !SpeechModel.allowsFullWarmup(after:188,seconds:.nan),
              !SpeechModel.allowsFullWarmup(after:64,seconds:-1) else {
            print("FAIL  Invalid preflight budget")
            return false
        }
        print("PASS  First use, unload and slow or invalid timing suppress extra full-model warmup")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = BarState(pasteboard:board)
        var testSignal = [Float](repeating:0,count:8000)
        guard !StreamingSpeech.hasSignal(testSignal),
              !StreamingSpeech.hasSignal([Float](repeating:0.01,count:8000)) else { return false }
        testSignal[1350] = 1
        guard !StreamingSpeech.hasSignal(testSignal) else { return false }
        for i in 1900..<4500 { testSignal[i] = Float(sin(Double(i)/10)*0.004) }
        guard StreamingSpeech.hasSignal(testSignal) else { return false }
        testSignal[7400] = .nan
        guard !StreamingSpeech.hasSignal(testSignal) else { return false }
        print("PASS  Second-pass signal guard rejects silence, DC, one click and invalid samples, accepts a quiet tone")
        var started = false
        var incomplete = false
        let early = StreamingSpeech()
        early.start(partial:{ _ in },level:{ _ in },fixture:{ _ in started = true },
                    completion:{ _,issue in incomplete = issue != nil })
        early.finish()
        await Task.yield()
        guard !started, incomplete else { return false }
        let setup = FirstRun(state:model)
        for page in 0...2 {
            setup.page = page
            let view = NSHostingView(rootView:SetupView(wizard:setup) { _ in })
            guard view.fittingSize.width <= 600, view.fittingSize.height <= 510 else { return false }
        }
        let clock = { ProcessInfo.processInfo.systemUptime }
        let cold = clock()
        do { try await SpeechModel.shared.prepare() }
        catch { print("FAIL  Parakeet model preparation"); return false }
        print("Model preparation ms",Int(1000*(clock()-cold)))
        do {
            let warmed = try await SpeechModel.shared.acquire()
            let pending = await warmed.stream.getPartialTranscript()
            SpeechModel.shared.release(warmed.stream,afterFailure:!pending.isEmpty)
            guard pending.isEmpty else { print("FAIL  Tokens escaped model preparation"); return false }
            print("PASS  Streaming model warmed before capture with an empty transcript")
        } catch { return false }
        let utterance = AVSpeechUtterance(string:"Blue sky over the lake")
        guard let voice = AVSpeechSynthesisVoice(language:"en-US") else { return false }
        utterance.voice = voice
        let speaker = AVSpeechSynthesizer()
        let audio = StreamingSpeech.Audio.makeStream(bufferingPolicy:.bufferingOldest(512))
        speaker.write(utterance) { data in
            guard let pcm = data as? AVAudioPCMBuffer else {
                audio.continuation.finish(throwing:StreamingSpeech.Failure.buffer)
                return
            }
            if pcm.frameLength == 0 { audio.continuation.finish() }
            else { StreamingSpeech.enqueue(pcm,audio.continuation) }
        }
        var samples: [AVAudioPCMBuffer] = []
        do {
            for try await pcm in audio.stream { samples.append(pcm) }
        } catch { return false }
        withExtendedLifetime(speaker) {}
        guard !samples.isEmpty else { return false }
        let durations = samples.map { Double($0.frameLength)/$0.format.sampleRate }
        print("Synthetic PCM ms",Int(durations.reduce(0,+)*1000),
              "longest packet ms",Int((durations.max() ?? 0)*1000))

        let field = NSTextView(frame:NSRect(x:0,y:0,width:450,height:100))
        let panel = NSPanel(contentRect:field.frame, styleMask:[.nonactivatingPanel,.titled],
                            backing:.buffered,defer:false)
        panel.alphaValue = 0
        panel.isReleasedWhenClosed = false
        panel.contentView = field
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        guard panel.makeFirstResponder(field) else { return false }
        let editor = NativeEditor(field)
        model.capture = { Insertion(editor) }
        model.verbatim = true
        for moved in [false,true] {
            model.reset()
            field.string = "RED SUN"
            field.setSelectedRange(NSRange(location:4,length:0))
            board.clearContents()
            guard board.setString("UNCHANGED",forType:.string) else { return false }
            model.begin(typing:true)
            guard model.destination != nil else { return false }
            model.stage = .finishing
            let stream = StreamingSpeech()
            let start = clock()
            var partial: TimeInterval?
            var input: TimeInterval?
            var stopped: TimeInterval?
            var lag: TimeInterval = 0
            var feed: Task<Void,Never>?
            let (words,issue): (String,String?) = await withCheckedContinuation { continuation in
                stream.start(partial:{ _ in
                    if partial == nil { partial = clock() }
                },level:{ _ in },fixture:{ sink in
                    input = clock()
                    // Pace in-memory speech by frame duration. Stop flushes the
                    // same queue as a real take, including the final short chunk.
                    feed = Task { @MainActor in
                        var next = clock()
                        for pcm in samples {
                            next += Double(pcm.frameLength)/pcm.format.sampleRate
                            let delay = next-clock()
                            do {
                                if delay > 0 {
                                    try await Task.sleep(for:.seconds(delay),tolerance:.milliseconds(1))
                                }
                            } catch { return }
                            if Task.isCancelled { return }
                            lag = max(lag,clock()-next)
                            StreamingSpeech.enqueue(pcm,sink)
                        }
                        if moved { field.setSelectedRange(NSRange(location:4,length:3)) }
                        stopped = clock()
                        stream.finish()
                    }
                },completion:{ words,issue in
                    continuation.resume(returning:(words,issue))
                })
            }
            feed?.cancel()
            if let input {
                print("Fixture input ms",Int((input-start)*1000),
                      "first live from input ms",partial.map { Int(($0-input)*1000) } ?? -1)
            }
            print("Feed lag ms",Int(lag*1000),"Stop to completion ms",stopped.map { Int((clock()-$0)*1000) } ?? -1)
            // This path only ever decodes the built-in, synthetic test clip.
            print("Synthetic packets", samples.count, "first partial ms", partial.map { Int(($0-start)*1000) } ?? -1,
                  "stop ms", stopped.map { Int(($0-start)*1000) } ?? -1, "heard", words.debugDescription)
            if let issue { print("FAIL  Decode interrupted", issue); return false }
            guard let stopped else { print("FAIL  No stop event"); return false }
            guard let partial, partial < stopped else { print("FAIL  No partial before Stop"); return false }
            guard DictationMetrics.wordErrorRate(reference:"Blue sky over the lake",transcript:words) == 0
            else { print("FAIL  Incorrect final synthetic phrase"); return false }
            model.finishedSpeech(words,issue:nil,explicitlyStopped:true)
            guard field.string == (moved ? "RED SUN" : "RED "+words+"SUN"),
                  board.string(forType:.string) == (moved ? words : "UNCHANGED"),
                  model.copiedAndHidden else { return false }
            print("PASS  Synthetic stream",moved ? "selection fallback" : "direct insertion",
                  "first partial ms",Int((partial-start)*1000),"stop to delivery ms",Int((clock()-stopped)*1000))
            do {
                let next = try await SpeechModel.shared.acquire()
                let pending = await next.stream.getPartialTranscript()
                let ended = await next.stream.eouDetected
                SpeechModel.shared.release(next.stream,afterFailure:ended || !pending.isEmpty)
                guard !ended && pending.isEmpty else { print("FAIL  Preview escaped the take"); return false }
            } catch { return false }
        }
        return true
    }
}
