import AVFoundation
import Foundation

// Explicit --speed-check only. Supply PROSE_SPEED_REPORT and optionally a
// synthetic mono PROSE_SPEED_WAV plus PROSE_SPEED_TEXT (second pair: suffix _2).
// No microphone, playback, clipboard, destination field or remote text service.
@MainActor enum SpeedCheck {
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private enum Problem: String, Error {
        case configuration, speechSynthesis, invalidAudio, invalidReference, modelAlreadyStarted
        case modelPreparation, interrupted, missingResults, cancelled
    }

    private struct Fixture {
        let reference: String
        let packets: [AVAudioPCMBuffer]
        let info: Info

        struct Info: Encodable {
            let id: String
            let synthesisRate: Float?
            let sampleRateHz: Double
            let audioMs: Double
            let firstSignalMs: Double
            let removedTailMs: Double
        }

        // Synthesis callbacks and WAV reads can return enormous chunks. Flatten
        // them once, outside the timed region, then packetize on the frame clock.
        init(id: String, reference: String, rate: Float?, buffers: [AVAudioPCMBuffer]) throws {
            guard DictationMetrics.wordErrorRate(reference: reference, transcript: "") == 1 else {
                throw Problem.invalidReference
            }
            guard let format = buffers.first?.format, format.channelCount == 1,
                  (8_000...96_000).contains(format.sampleRate),
                  let output = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
            else { throw Problem.invalidAudio }
            let hz = format.sampleRate
            var samples = [Float]()
            for buffer in buffers {
                let n = Int(buffer.frameLength)
                guard buffer.format == format, buffer.stride == 1,
                      Double(samples.count + n) <= 10 * hz else { throw Problem.invalidAudio }
                if let data = buffer.floatChannelData {
                    samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
                } else if let data = buffer.int16ChannelData {
                    for i in 0..<n { samples.append(Float(data[0][i]) / 32768) }
                } else { throw Problem.invalidAudio }
            }
            // Long synthetic trailing silence lets the recognizer finish before
            // Stop. Retain the leading silence, and at most 40 ms after signal.
            guard samples.allSatisfy({ $0.isFinite }),
                  let first = samples.firstIndex(where: { abs($0) >= 0.002 }),
                  let last = samples.lastIndex(where: { abs($0) >= 0.002 }),
                  Double(last - first) >= hz * 0.25 else { throw Problem.invalidAudio }
            // The fixed public WAV is also used on Windows. Preserve every
            // sample for the same-input comparison, including quiet ends.
            let end = id == "public-reading" ? samples.count : min(samples.count, last + 1 + Int(hz * 0.040))
            let size = Int((hz * 0.020).rounded())
            var frames = [AVAudioPCMBuffer]()
            for i in stride(from: 0, to: end, by: size) {
                let count = min(size, end - i)
                guard let packet = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(count)),
                      let data = packet.floatChannelData else { throw Problem.invalidAudio }
                packet.frameLength = AVAudioFrameCount(count)
                samples.withUnsafeBufferPointer { source in
                    data[0].update(from: source.baseAddress!.advanced(by: i), count: count)
                }
                frames.append(packet)
            }
            self.reference = reference
            packets = frames
            info = Info(id: id, synthesisRate: rate, sampleRateHz: hz,
                        audioMs: Double(end) * 1000 / hz, firstSignalMs: Double(first) * 1000 / hz,
                        removedTailMs: Double(samples.count - end) * 1000 / hz)
        }
    }

    private static func wav(_ path: String, _ text: String, id: String) throws -> Fixture {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.pathExtension.lowercased() == "wav" else { throw Problem.configuration }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.channelCount == 1, (8_000...96_000).contains(format.sampleRate),
              file.length > 0, Double(file.length) <= 10 * format.sampleRate,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
        else { throw Problem.invalidAudio }
        try file.read(into: pcm)
        guard Int64(pcm.frameLength) == file.length else { throw Problem.invalidAudio }
        return try Fixture(id: id, reference: text, rate: nil, buffers: [pcm])
    }

    static func packets(for text:String, rate:Float = 0.48) async throws -> [AVAudioPCMBuffer] {
        try await synthesize(rate:rate,id:"demo",text:text).packets
    }

    // Only the CI-owned reading from the checked-in benchmark manifest.
    static func reading(at file:URL, reference:String) throws -> [AVAudioPCMBuffer] {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RUNNER_ENVIRONMENT"] == "github-hosted",
              ["LibriSpeech-1272-135031-0018.wav","Prose-pace.wav"].contains(file.lastPathComponent),
              file.deletingLastPathComponent().path == environment["RUNNER_TEMP"]
        else { throw Problem.configuration }
        return try wav(file.path,reference,id:"public-reading").packets
    }

    private static func synthesize(rate: Float, id: String,
                                   text:String = "I might be free on Friday after six") async throws -> Fixture {
        guard let voice = AVSpeechSynthesisVoice(language: "en-US") else { throw Problem.speechSynthesis }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
        let speaker = AVSpeechSynthesizer()
        let (stream, sink) = StreamingSpeech.Audio.makeStream(bufferingPolicy: .bufferingOldest(512))
        let limit = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            sink.finish(throwing: Problem.speechSynthesis)
        }
        defer { limit.cancel(); speaker.stopSpeaking(at: .immediate) }
        speaker.write(utterance) { data in
            guard let pcm = data as? AVAudioPCMBuffer else {
                sink.finish(throwing: Problem.speechSynthesis)
                return
            }
            if pcm.frameLength == 0 { sink.finish() }
            else { StreamingSpeech.enqueue(pcm, sink) }
        }
        var buffers = [AVAudioPCMBuffer]()
        for try await pcm in stream {
            guard buffers.count < 1024 else { throw Problem.speechSynthesis }
            buffers.append(pcm)
        }
        guard !buffers.isEmpty else { throw Problem.speechSynthesis }
        return try Fixture(id: id, reference: text, rate: rate, buffers: buffers)
    }

    private static func fixtures(_ env: [String:String]) async throws -> [Fixture] {
        let keys = ["PROSE_SPEED_WAV", "PROSE_SPEED_TEXT", "PROSE_SPEED_WAV_2", "PROSE_SPEED_TEXT_2"]
        if keys.contains(where: { env[$0] != nil }) {
            guard let path = env[keys[0]], let text = env[keys[1]] else { throw Problem.configuration }
            var clips = [try wav(path, text, id: "wav1")]
            if env[keys[2]] != nil || env[keys[3]] != nil {
                guard let path = env[keys[2]], let text = env[keys[3]] else { throw Problem.configuration }
                clips.append(try wav(path, text, id: "wav2"))
            }
            return clips
        }
        let slow = try await synthesize(rate: 0.43, id: "tts1")
        let fast = try await synthesize(rate: 0.55, id: "tts2")
        return [slow, fast]
    }

    private struct Sample: Encodable {
        let fixture: String
        var startToFixtureMs: Double?
        var firstLivePartialMs: Double?
        var startToStopMs: Double?
        var stopToFinalMs: Double?
        var maxFeedLagMs: Double = 0
        var elapsedMs: Double = 0
        var partialOnlyAfterStop = false
        var wordErrorRate: Double?
        var failure: String?
    }

    // One callback owns completion. The watchdog is also needed before the
    // fixture starts, when StreamingSpeech's own Stop timeout isn't armed yet.
    @MainActor private final class Take {
        let fixture: Fixture
        let stream = StreamingSpeech()
        var sample: Sample
        var started: TimeInterval = 0
        var stopped: TimeInterval?
        var result: CheckedContinuation<Sample,Never>?
        var producer: Task<Void,Never>?
        var limit: Task<Void,Never>?

        init(_ fixture: Fixture) {
            self.fixture = fixture
            sample = Sample(fixture: fixture.info.id)
        }

        func measure() async -> Sample {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    result = continuation
                    limit = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .seconds(18)) } catch { return }
                        self?.end(failure: "watchdog")
                    }
                    started = SpeedCheck.now
                    stream.start(partial: { [weak self] words in
                        guard let self, !words.isEmpty, self.sample.firstLivePartialMs == nil else { return }
                        if stopped == nil { sample.firstLivePartialMs = (SpeedCheck.now - started) * 1000 }
                        else { sample.partialOnlyAfterStop = true }
                    }, level: { _ in }, fixture: { [weak self] sink in
                        guard let self else { return }
                        let origin = SpeedCheck.now
                        sample.startToFixtureMs = (origin - started) * 1000
                        producer = Task { @MainActor [weak self] in
                            await self?.feed(sink, origin: origin)
                        }
                    }, completion: { [weak self] words, issue in
                        self?.end(words: words, failure: issue == nil ? nil : "recognition")
                    })
                }
            } onCancel: {
                Task { @MainActor in self.end(failure: "cancelled") }
            }
        }

        private func feed(_ sink: StreamingSpeech.Audio.Continuation, origin: TimeInterval) async {
            var frames = 0
            for packet in fixture.packets {
                frames += Int(packet.frameLength)
                let deadline = origin + Double(frames) / fixture.info.sampleRateHz
                let remaining = deadline - SpeedCheck.now
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining), tolerance:.milliseconds(1)) } catch { return }
                }
                guard !Task.isCancelled, result != nil else { return }
                sample.maxFeedLagMs = max(sample.maxFeedLagMs, (SpeedCheck.now - deadline) * 1000)
                StreamingSpeech.enqueue(packet, sink)
            }
            // Never wait for a partial or inject silence before requesting Stop.
            let stop = SpeedCheck.now
            stopped = stop
            sample.startToStopMs = (stop - started) * 1000
            stream.finish()
        }

        private func end(words: String = "", failure: String?) {
            let finished = SpeedCheck.now
            guard let continuation = result else { return }
            result = nil
            producer?.cancel()
            limit?.cancel()
            sample.elapsedMs = (finished - started) * 1000
            if let stopped, failure == nil, !words.isEmpty {
                sample.stopToFinalMs = (finished - stopped) * 1000
                if fixture.info.synthesisRate != nil, ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
                    print("Built-in synthetic take",fixture.info.id,words.debugDescription)
                }
                sample.wordErrorRate = DictationMetrics.wordErrorRate(reference: fixture.reference, transcript: words)
                if sample.wordErrorRate == nil { sample.failure = "unscorable" }
            } else {
                sample.failure = failure ?? "noFinal"
                stream.cancel()
            }
            continuation.resume(returning: sample)
        }
    }

    private struct Distribution: Encodable {
        let n: Int
        let missing: Int
        let p50Ms: Double?
        let p95Ms: Double?
        let maxMs: Double?

        init(_ values: [Double?]) {
            let sorted = values.compactMap { $0 }.sorted()
            n = sorted.count
            missing = values.count - sorted.count
            p50Ms = sorted.isEmpty ? nil : sorted[(sorted.count - 1) / 2]
            p95Ms = sorted.isEmpty ? nil : sorted[(95 * sorted.count - 1) / 100]
            maxMs = sorted.last
        }
    }

    private struct Summary: Encodable {
        let attempted: Int
        let firstLivePartial: Distribution
        let stopToFinal: Distribution
        let maxFeedLag: Distribution
        let scored: Int
        let exact: Int
        let meanTakeWER: Double?
        let meanTakeWERCountingMissingAsEmpty: Double?

        init(_ rows: [Sample]) {
            attempted = rows.count
            firstLivePartial = Distribution(rows.map { $0.firstLivePartialMs })
            stopToFinal = Distribution(rows.map { $0.stopToFinalMs })
            maxFeedLag = Distribution(rows.map { $0.startToStopMs == nil ? nil : $0.maxFeedLagMs })
            let rates = rows.compactMap { $0.wordErrorRate }
            scored = rates.count
            exact = rates.filter { $0 == 0 }.count
            meanTakeWER = rates.isEmpty ? nil : rates.reduce(0,+) / Double(rates.count)
            meanTakeWERCountingMissingAsEmpty = rows.isEmpty ? nil :
                (rates.reduce(0,+) + Double(rows.count - rates.count)) / Double(rows.count)
        }
    }

    private struct Report: Encodable {
        let version = 1
        let protocolNote = "Paced mono PCM, 20 ms packets. Start precedes StreamingSpeech.start. Live partial precedes Stop. Stop follows the last packet immediately. Final ends at the completion callback. No microphone, app launch, formatting or insertion in timings."
        let statsNote = "Nearest-rank percentiles over observed events only. Missing counts are explicit. WER is the mean of per-take word error rates. Repeated fixtures measure repeatability on these clips."
        let modelNote = "First prepare in an unloaded process, including any downloads. Disk and OS caches are not cleared. First recognition is separate from warm trials."
        var status = "incomplete"
        var secondPass = false
        var requestedWarmRuns = 0
        var fixtures = [Fixture.Info]()
        var coldModelLoadMs: Double?
        var firstTake: Sample?
        var warmRuns = [Sample]()
        var warm: Summary?
        var warmByFixture = [String:Summary]()
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PROSE_SPEED_REPORT"], path.hasPrefix("/") else {
            print("FAIL  Set PROSE_SPEED_REPORT to an absolute JSON path.")
            return false
        }
        var report = Report()
        report.secondPass = SpeechModel.shared.precision
        do {
            guard let count = Int(env["PROSE_SPEED_RUNS"] ?? "20"), (2...40).contains(count) else {
                throw Problem.configuration
            }
            report.requestedWarmRuns = count
            let clips = try await fixtures(env)
            report.fixtures = clips.map { $0.info }
            guard SpeechModel.shared.phase == .unloaded else { throw Problem.modelAlreadyStarted }
            let start = now
            do { try await SpeechModel.shared.prepare() } catch { throw Problem.modelPreparation }
            report.coldModelLoadMs = (now - start) * 1000
            for index in 0...count {
                try Task.checkCancellation()
                guard SpeechModel.shared.phase == .ready else { throw Problem.interrupted }
                let sample = await Take(clips[index % clips.count]).measure()
                if index == 0 { report.firstTake = sample }
                else { report.warmRuns.append(sample) }
                // A failed take can unload the decoder. Never silently relabel
                // a reload as warm, retry a failure or discard a slow take.
                if sample.failure != nil { throw Problem.interrupted }
            }
            report.status = report.warmRuns.allSatisfy { $0.firstLivePartialMs != nil }
                ? "complete" : Problem.missingResults.rawValue
        } catch let problem as Problem {
            report.status = problem.rawValue
        } catch {
            report.status = Task.isCancelled ? Problem.cancelled.rawValue : Problem.invalidAudio.rawValue
        }
        report.warm = Summary(report.warmRuns)
        for clip in report.fixtures {
            report.warmByFixture[clip.id] = Summary(report.warmRuns.filter { $0.fixture == clip.id })
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            print("FAIL  Could not save the speed report.")
            return false
        }
        print("Parakeet speed check", report.status, "warm attempts", report.warmRuns.count,
              "exact matches", report.warm?.exact ?? 0)
        return report.status == "complete"
    }
}
