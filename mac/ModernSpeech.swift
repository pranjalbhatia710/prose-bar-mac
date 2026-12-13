import AVFoundation
import Foundation
import Speech

/// Main-thread lifecycle, after permission checks in SpeechInput.
@available(macOS 26.0, *)
final class ModernSpeech {
    private enum Source { case microphone, synthetic(String) }
    private enum Failure: Error {
        case unavailable, input, conversion, interrupted, incomplete

        var message: String {
            switch self {
            case .unavailable: return "The US English transcription model isn’t installed or available. Switch to standard dictation."
            case .input: return "Check your microphone in System Settings → Sound → Input and try again."
            case .conversion: return "Couldn’t process this audio format. Check the input device and try again."
            case .interrupted: return "Audio was interrupted. Please dictate again."
            case .incomplete: return "No complete, final transcript arrived. Please dictate again."
            }
        }
    }

    private typealias Audio = AsyncThrowingStream<AVAudioPCMBuffer, Error>

    // Keep one snapshot per recording, including results received while the
    // analyzer drains after Stop. Only a nonblank final can settle a preview.
    struct Transcript {
        private var committed = ""
        private var pending = ""

        var preview: String { committed + pending }

        mutating func receive(_ text: String, isFinal: Bool) {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if isFinal && pending.isEmpty { committed += text }
                return
            }
            if isFinal {
                committed += text
                pending = ""
            } else {
                pending = text
            }
        }

        func outcome(issue: String?) -> (text: String, issue: String?) {
            let text = preview.trimmingCharacters(in: .whitespacesAndNewlines)
            if let issue { return (text, issue) }
            if text.isEmpty { return ("", Failure.incomplete.message) }
            if !pending.isEmpty { return (text, "Only a partial transcript arrived. Check the last words.") }
            return (text, nil)
        }
    }

    private final class Run {
        let partial: (String) -> Void
        let level: (Double) -> Void
        let completion: (String, String?) -> Void
        let audio = Audio.makeStream(bufferingPolicy: .bufferingOldest(256))
        var engine: AVAudioEngine?
        var synthesizer: AVSpeechSynthesizer?
        var observer: NSObjectProtocol?
        var work: Task<Void, Never>?
        var finishing = false
        var transcript = Transcript()

        init(_ partial: @escaping (String) -> Void, _ level: @escaping (Double) -> Void,
             _ completion: @escaping (String, String?) -> Void) {
            self.partial = partial
            self.level = level
            self.completion = completion
        }

        func capture(_ source: Source) throws {
            let sink = audio.continuation
            switch source {
            case .synthetic(let phrase):
                let speaker = AVSpeechSynthesizer()
                synthesizer = speaker
                let utterance = AVSpeechUtterance(string: phrase)
                guard let voice = AVSpeechSynthesisVoice(language: "en-US") else { throw Failure.unavailable }
                utterance.voice = voice
                speaker.write(utterance) { buffer in
                    guard let pcm = buffer as? AVAudioPCMBuffer else {
                        sink.finish(throwing: Failure.conversion)
                        return
                    }
                    if pcm.frameLength == 0 { sink.finish() }
                    else { ModernSpeech.enqueue(pcm, into: sink) }
                }
            case .microphone:
                let device = AVAudioEngine()
                let node = device.inputNode
                let hardware = node.inputFormat(forBus: 0)
                let format = node.outputFormat(forBus: 0)
                guard hardware.channelCount > 0, hardware.sampleRate > 0,
                      format.channelCount > 0, format.sampleRate == hardware.sampleRate else {
                    throw Failure.input
                }
                let deadline = DispatchTime.now() + .seconds(55)
                node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                    guard DispatchTime.now() < deadline else {
                        sink.finish(throwing: Failure.interrupted)
                        return
                    }
                    ModernSpeech.enqueue(buffer, into: sink)
                }
                engine = device
                observer = NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange, object: device, queue: nil
                ) { _ in sink.finish(throwing: Failure.interrupted) }
                device.prepare()
                do { try device.start() } catch { throw Failure.input }
            }
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let engine {
                engine.stop()
                engine.inputNode.removeTap(onBus: 0)
            }
            engine = nil
            audio.continuation.finish()
            synthesizer?.stopSpeaking(at: .immediate)
            synthesizer = nil
        }
    }

    private var current: Run?

    deinit { cancel() }

    func start(vocabulary: [String], partial: @escaping (String) -> Void, level: @escaping (Double) -> Void,
               completion: @escaping (String, String?) -> Void) {
        begin(.microphone, vocabulary, Run(partial, level, completion))
    }

    private func begin(_ source: Source, _ vocabulary: [String], _ run: Run) {
        cancel()
        current = run
        run.work = Task { @MainActor [weak self, weak run] in
            guard let run else { return }
            do {
                // Require an installed locale directly. AssetInventory can
                // report .supported even for a working local en_US model.
                guard SpeechTranscriber.isAvailable,
                      let locale = await SpeechTranscriber.installedLocales.first(where: {
                          $0.language.languageCode == "en" && $0.region == "US"
                      }) else { throw Failure.unavailable }
                let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
                else { throw Failure.unavailable }
                guard self?.current === run, !run.finishing else { return }
                try run.capture(source)
                try await Self.transcribe(run.audio, module, format, vocabulary,
                    result: { [weak self, weak run] text, isFinal in
                        guard let run, self?.current === run else { return }
                        run.transcript.receive(text, isFinal: isFinal)
                        if !run.finishing { run.partial(run.transcript.preview) }
                    }, level: { [weak self, weak run] value in
                        guard let run, self?.current === run, !run.finishing else { return }
                        run.level(value)
                    })
                if case .microphone = source, !run.finishing { throw Failure.interrupted }
                self?.complete(run, nil)
            } catch {
                self?.complete(run, (error as? Failure ?? .incomplete).message)
            }
        }
        // Bound even a stalled model lookup, disconnected device or missing
        // end-of-synthesis callback. A timeout never commits the preview.
        let timeout = if case .synthetic = source { 20 } else { 60 }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(timeout)) { [weak self, weak run] in
            if let run { self?.complete(run, Failure.incomplete.message) }
        }
    }

    func finish() {
        guard let run = current, !run.finishing else { return }
        run.finishing = true
        guard run.engine != nil else { complete(run, Failure.incomplete.message); return }
        run.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak run] in
            if let run { self?.complete(run, Failure.incomplete.message) }
        }
        run.level(0)
    }

    private func complete(_ run: Run, _ issue: String?) {
        guard current === run else { return }
        let outcome = run.transcript.outcome(issue: issue)
        cancel()
        run.completion(outcome.text, outcome.issue)
    }

    func cancel() {
        guard let run = current else { return }
        current = nil
        run.work?.cancel()
        run.work = nil
        run.stop()
    }

    /// The tap may reuse sample memory as soon as this returns. Copy all planes
    /// before crossing queues. An overrun fails the take instead of losing words.
    private static func enqueue(_ pcm: AVAudioPCMBuffer, into sink: Audio.Continuation) {
        guard pcm.frameLength > 0 else { return }
        guard let copy = copyFrames(pcm, from: 0, count: pcm.frameLength) else {
            sink.finish(throwing: Failure.conversion)
            return
        }
        if case .dropped = sink.yield(copy) { sink.finish(throwing: Failure.interrupted) }
    }

    private static func copyFrames(_ pcm: AVAudioPCMBuffer, from offset: AVAudioFrameCount,
                                   count: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard offset <= pcm.frameLength, count > 0, count <= pcm.frameLength - offset,
              let copy = AVAudioPCMBuffer(pcmFormat: pcm.format, frameCapacity: count) else { return nil }
        copy.frameLength = count
        let input = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        let output = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let bytes = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
        let start = Int(offset) * bytes
        let size = Int(count) * bytes
        guard input.count == output.count, bytes > 0 else { return nil }
        for (src, dst) in zip(input, output) {
            guard let from = src.mData, let to = dst.mData,
                  start + size <= Int(src.mDataByteSize), size == Int(dst.mDataByteSize) else { return nil }
            memcpy(to, from.advanced(by: start), size)
        }
        return copy
    }

    private static func transcribe(_ audio: (stream: Audio, continuation: Audio.Continuation),
                                   _ module: SpeechTranscriber, _ format: AVAudioFormat, _ vocabulary: [String],
                                   result: @escaping @MainActor (String, Bool) -> Void,
                                   level: @escaping @MainActor (Double) -> Void) async throws {
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
        let results = Task {
            do {
                for try await segment in module.results {
                    try Task.checkCancellation()
                    await result(String(segment.text.characters), segment.isFinal)
                }
            } catch {
                audio.continuation.finish(throwing: error)
                throw error
            }
        }
        try await withTaskCancellationHandler {
            do {
                if !vocabulary.isEmpty {
                    // Best effort. Apple only promises biasing for DictationTranscriber.
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = Array(vocabulary.prefix(100))
                    try await analyzer.setContext(context)
                }
                try await analyzer.start(inputSequence: stream)
                var converter: AVAudioConverter?
                var nextLevel = DispatchTime.now()
                for try await pcm in audio.stream {
                    try Task.checkCancellation()
                    if DispatchTime.now() >= nextLevel {
                        await level(SpeechInput.meter(pcm))
                        nextLevel = DispatchTime.now() + .milliseconds(45)
                    }
                    if converter == nil { converter = AVAudioConverter(from: pcm.format, to: format) }
                    guard let converter, converter.inputFormat == pcm.format else { throw Failure.conversion }
                    try convert(pcm, converter, sink)
                }
                try Task.checkCancellation()
                guard let converter else { throw Failure.incomplete }
                try convert(nil, converter, sink)
                sink.finish()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try await results.value
            } catch {
                sink.finish()
                results.cancel()
                if !Task.isCancelled { await analyzer.cancelAndFinishNow() }
                throw error
            }
        } onCancel: {
            results.cancel()
            sink.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    // Keep the resampler's phase across buffers. Offer each sample once, then
    // signal temporary starvation. Only the final nil call drains the tail.
    private static func convert(_ pcm: AVAudioPCMBuffer?, _ converter: AVAudioConverter,
                                _ sink: AsyncStream<AnalyzerInput>.Continuation) throws {
        var offset: AVAudioFrameCount = 0
        var badInput = false
        while true {
            try Task.checkCancellation()
            guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4096)
            else { throw Failure.conversion }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { requested, state in
                guard let pcm else { state.pointee = .endOfStream; return nil }
                guard offset < pcm.frameLength else { state.pointee = .noDataNow; return nil }
                let count = min(requested, pcm.frameLength - offset)
                let input = count == pcm.frameLength ? pcm : copyFrames(pcm, from: offset, count: count)
                guard let input else { badInput = true; state.pointee = .noDataNow; return nil }
                offset += count
                state.pointee = .haveData
                return input
            }
            guard !badInput, status != .error, error == nil else { throw Failure.conversion }
            if out.frameLength > 0 {
                guard case .enqueued = sink.yield(AnalyzerInput(buffer: out)) else { throw Failure.interrupted }
            }
            switch status {
            case .haveData where out.frameLength > 0: continue
            case .inputRanDry where offset == pcm?.frameLength: return
            case .endOfStream where pcm == nil: return
            default: throw Failure.conversion
            }
        }
    }

    /// In-memory ASR smoke check. No microphone, speaker playback or files.
    @MainActor static func syntheticCheck() async -> Bool {
        let phrase = "Blue sky over the lake"
        let check = ModernSpeech()
        defer { check.cancel() }
        return await withCheckedContinuation { continuation in
            check.begin(.synthetic(phrase), [], Run({ _ in }, { _ in }) { text, issue in
                let words = text.lowercased().split(whereSeparator: { !$0.isLetter })
                continuation.resume(returning: issue == nil && words == phrase.lowercased().split(separator: " "))
            })
        }
    }
}
