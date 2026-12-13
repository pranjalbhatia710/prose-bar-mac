import AVFoundation
import Foundation

// Fresh process, already installed weights. No call to the download path,
// input device, destination app or clipboard. Never retain the decoded text.
@MainActor enum ResumeCheck {
    private static let reference = "Oh no, I'm quite sure he didn't."
    private static var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    private enum Trial:String {
        case restart, warm, queuedStop, overflow, duringWarmup
    }

    private static func check(_ trial:Trial, _ packets:[AVAudioPCMBuffer]) async -> Bool {
        let model = SpeechModel.shared
        if trial == .restart || trial == .queuedStop {
            model.unload()
            guard model.phase == .unloaded, model.canBufferStartup else {
                print("FAIL  Missing locally installed preview or final model")
                return false
            }
        }
        let stream = StreamingSpeech()
        var input:TimeInterval?
        var partial:TimeInterval?
        var stopped:TimeInterval?
        var late = 0.0
        var feed:Task<Void,Never>?
        var beforeReady = false
        let began = now
        let (words,issue):(String,String?) = await withCheckedContinuation { result in
            stream.start(partial:{ _ in
                if partial == nil && stopped == nil { partial = now }
            },level:{ _ in },fixture:{ sink in
                input = now
                beforeReady = model.phase != .ready
                if trial == .queuedStop || trial == .overflow {
                    // Stress the EOF race deliberately. All packets are queued
                    // in one actor turn. This is separate from the paced trials.
                    let count = trial == .overflow ? 400 : packets.count
                    for i in 0..<count { StreamingSpeech.enqueue(packets[i%packets.count],sink) }
                    stopped = now
                    stream.finish()
                    return
                }
                feed = Task { @MainActor in
                    let origin = now
                    var frames = 0
                    for packet in packets {
                        frames += Int(packet.frameLength)
                        let wait = origin+Double(frames)/16000-now
                        if wait > 0 {
                            do { try await Task.sleep(for:.seconds(wait),tolerance:.milliseconds(1)) }
                            catch { return }
                        }
                        guard !Task.isCancelled else { return }
                        late = max(late,now - (origin+Double(frames)/16000))
                        StreamingSpeech.enqueue(packet,sink)
                    }
                    stopped = now
                    stream.finish()
                }
            },completion:{ result.resume(returning:($0,$1)) })
        }
        feed?.cancel()
        let ended = now
        guard let input, let stopped else {
            print("FAIL  No complete input window for",trial.rawValue)
            return false
        }
        let exact = DictationMetrics.wordErrorRate(reference:reference,transcript:words) == 0
        let ok:Bool
        if trial == .overflow {
            ok = issue != nil && words.isEmpty && partial == nil
        } else {
            guard let t = stream.trace, t.samples == 39119 else {
                print("FAIL  Decoder did not receive the complete reading")
                return false
            }
            print("PHASE",trial.rawValue,t.samples,t.encoderFrames,
                  "feed",Int(late*1000),"drain",Int(t.drainMs),"setup",Int(t.setupMs),"decode",Int(t.decodeMs))
            let alreadyOpen = trial == .warm || trial == .duringWarmup
            ok = issue == nil && exact && beforeReady == !alreadyOpen &&
                (!alreadyOpen || partial != nil) && (trial != .duringWarmup || input-began < 0.5)
        }
        print(ok ? "PASS " : "FAIL ", "Local reopen",trial.rawValue,
              "input ms",Int((input-began)*1000), "first live ms",partial.map { Int(($0-input)*1000) } ?? -1,
              "stop to final ms",Int((ended-stopped)*1000),"input before ready",beforeReady,
              "exact",exact,"refusal",issue != nil)
        return ok
    }

    private static func boundary(_ packets:[AVAudioPCMBuffer]) async throws -> Bool {
        let pair = try await SpeechModel.shared.acquire(installedOnly:true)
        defer { SpeechModel.shared.release(pair.stream,afterFailure:false) }
        guard let full = pair.finalPass, let windows = pair.compact, windows.medium == nil else { return false }
        let end = (windows.short.frames-3)*1280
        // Keep checking both sides of the rejected 112-frame route, too.
        let nextEnd = (ShortEncoder.mediumFrames-3)*1280
        var speech = [Float]()
        for packet in packets {
            guard let p = packet.floatChannelData?[0] else { return false }
            speech.append(contentsOf:UnsafeBufferPointer(start:p,count:Int(packet.frameLength)))
        }
        // Put both negatives at the end, not in a prefix that would still
        // be visible if a truncated buffer silently lost the last seconds.
        guard speech.count == 39119, end > speech.count else { return false }
        guard let worker = pair.prefixPass else { return false }
        let silence = [Float](repeating:0,count:250880)
        let silent = CompletedWindows()
        silent.anticipate(silence,pair:pair,previous:64)
        silent.offer(silence,worker:worker,stream:pair.stream)
        guard !silent.isRunning, try await silent.finish() == nil else { return false }
        let cancelled = CompletedWindows()
        cancelled.offer(Array(silence.dropLast(speech.count)) + speech,worker:worker,stream:pair.stream)
        guard cancelled.isRunning else { return false }
        cancelled.cancel()
        guard try await cancelled.finish() == nil, !cancelled.isRunning else { return false }
        print("PASS  Quiet recording starts no worker. Cancellation discards the take cache")
        for size in [end,end+1,nextEnd,nextEnd+1] {
            let pcm = [Float](repeating:0,count:size-speech.count) + speech
            let selected = try await ShortEncoder.recognize(pcm,using:windows.select(pcm.count),otherwise:full)
            let expected = size == end ? 64 : 188
            let exact = DictationMetrics.wordErrorRate(reference:reference,transcript:selected.words) == 0
            print("BOUNDARY",size,"frames",selected.frames,"exact",exact)
            guard selected.frames == expected, exact else { return false }
            if size == end {
                let recovery = try await ShortEncoder.route(pcm.count,frames:expected,short:{
                    throw ShortEncoder.Problem.schema
                },original:{
                    try await ShortEncoder.recognize(pcm,using:nil,otherwise:full).words
                })
                guard recovery.frames == 188, recovery.words.utf8.elementsEqual(selected.words.utf8) else { return false }
                print("PASS  Forced compact decoder failure recovered identical full-window text")
            }
        }
        return true
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNNER_ENVIRONMENT"] == "github-hosted", SpeechModel.shared.precision,
              let temp = env["RUNNER_TEMP"] else { return false }
        let file = URL(fileURLWithPath:temp).appendingPathComponent("LibriSpeech-1272-135031-0018.wav")
        guard let packets = try? SpeedCheck.reading(at:file,reference:reference),
              packets.allSatisfy({ $0.format.sampleRate == 16000 }),
              packets.reduce(0,{ $0+Int($1.frameLength) }) == 39119
        else { print("FAIL  Check the full public PCM length"); return false }
        print("Local reopen 39119 samples per complete take. No microphone. Timings exclude device access.")
        for trial in [Trial.restart,.warm,.queuedStop,.overflow] {
            if !(await check(trial,packets)) { return false }
        }
        // A hotkey during a blocked launch prediction must reach the real
        // input path well before the four-second startup watchdog. The
        // public clip and both actual engines are identical to the warm run.
        let model = SpeechModel.shared
        model.unload()
        let signal = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingOldest(1))
        let launch = Task { @MainActor in
            await model.prepareAtLaunch {
                signal.continuation.yield(())
                try await Task.sleep(for:.seconds(5))
            }
            signal.continuation.finish()
        }
        var iterator = signal.stream.makeAsyncIterator()
        guard await iterator.next() != nil else { await launch.value; return false }
        let ok = await check(.duringWarmup, packets)
        await launch.value
        if env["PROSE_BOUNDARY"] == "1", (try? await boundary(packets)) != true {
            print("FAIL  Check short-window boundary and recovery")
            return false
        }
        return ok
    }
}
