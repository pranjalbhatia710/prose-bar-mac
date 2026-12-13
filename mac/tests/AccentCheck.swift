import AVFoundation
import Foundation
import FluidAudio

#if PROSE_TIMING_BUILD
// Excluded from the shipping binary. Only the causal decoder's left
// context and stride can vary. The final pass always sees the raw take.
enum TimingVariant {
    static let variant = ProcessInfo.processInfo.environment["PROSE_PREVIEW"] ?? "control"
    static let small = variant == "short" || variant == "short-warm"
    static let padding:Double = variant == "shift" ? 0.48 : (variant == "early" ? 0.24 : 0.32)
    static let preheat = variant == "short-warm" || variant == "warm"
    static let trace = CommandLine.arguments.contains("--stream-check")
}
#endif

// Explicit --accent-check on a hosted runner. Only test-set audio enters the
// real recognizer. References are used for scoring after the final callback.
@MainActor enum AccentCheck {
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private enum Problem: String, Error { case manifest, audio, model, cancelled }

    private struct Manifest: Decodable {
        let split:String?
        let revision: String
        let clips: [Clip]
    }

    private struct Clip: Decodable {
        let id: String
        let pair: Int
        let accent: String
        let pace: String
        let seconds: Double
        let reference: String
        let referenceWords: Int
    }

    private struct Fixture {
        let clip: Clip
        let seconds: Double
        let packets: [AVAudioPCMBuffer]

        init(_ clip: Clip, directory: URL, holdout:Bool) throws {
            guard clip.id.range(of: #"^edacc_[0-9]{2}_[0-9]{5}$"#, options: .regularExpression) != nil,
                  (1...(holdout ? 12 : 8)).contains(clip.pair),
                  (holdout ? (5...25) : (6...16)).contains(clip.referenceWords),
                  clip.reference.split(whereSeparator: { $0.isWhitespace }).count == clip.referenceWords,
                  DictationMetrics.wordErrorRate(reference: clip.reference, transcript: "") == 1
            else { throw Problem.manifest }
            let url = directory.appendingPathComponent(clip.id + ".wav")
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let format = file.processingFormat
            let duration = Double(file.length) / 16_000
            let wpm = Double(clip.referenceWords) * 60 / duration
            let expected = holdout ? (80.0...270.0) : (clip.pace == "slower" ? (100.0...160.0) : (180.0...245.0))
            guard format.channelCount == 1, format.sampleRate == 16_000,
                  (holdout ? (1.2...8.0) : (1.5...5.1)).contains(duration),
                  abs(duration - clip.seconds) < 0.002, expected.contains(wpm)
            else { throw Problem.audio }
            var remaining = file.length
            var packets = [AVAudioPCMBuffer]()
            while remaining > 0 {
                let size = AVAudioFrameCount(min(320, remaining))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size)
                else { throw Problem.audio }
                try file.read(into: buffer)
                guard buffer.frameLength == size else { throw Problem.audio }
                packets.append(buffer)
                remaining -= Int64(size)
            }
            self.clip = clip
            self.seconds = duration
            self.packets = packets
        }
    }

    private struct Row: Encodable {
        let id: String
        let pair: Int
        let accent: String
        let pace: String
        let wpm: Double
        let audioMs: Double
        let referenceWords: Int
        let errors: Int
        let wordErrorRate: Double
        let swappedReferenceErrors: Int
        let firstLivePartialMs: Double?
        let firstWordCorrect: Bool
        let previewErrors: Int
        let reviewFlag: Bool
        let stopToFinalMs: Double?
        let maxFeedLagMs: Double
        let failure: String?
        let elapsedMs: Double
        let afterStopMs: Double?
        let lastPhase: String
        let exceededOriginalDeadline: Bool
        let timing: StreamingSpeech.FinalTrace?
        var matchesFullWindow: Bool? = nil
    }

    @MainActor private final class Take {
        let fixture: Fixture
        let other: Clip
        let stream = StreamingSpeech()
        var result: CheckedContinuation<Row, Never>?
        var producer: Task<Void, Never>?
        var watchdog: Task<Void, Never>?
        var started: TimeInterval = 0
        var stopped: TimeInterval?
        var firstPartialMs: Double?
        var firstWord: String?
        var lastPreview = ""
        var maxLagMs = 0.0
        var observed = ""

        init(_ fixture: Fixture, other: Clip) {
            self.fixture = fixture
            self.other = other
        }

        func measure() async -> Row {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    result = continuation
                    watchdog = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(13)) } catch { return }
                        end(failure: "feed-timeout")
                    }
                    started = AccentCheck.now
                    stream.start(partial: { [self] words in
                        if stopped == nil, firstPartialMs == nil, !words.isEmpty {
                            firstPartialMs = (AccentCheck.now - started) * 1000
                            firstWord = DictationMetrics.words(words)?.first
                        }
                        if stopped == nil && !words.isEmpty { lastPreview = words }
                    }, level: { _ in }, fixture: { [self] sink in
                        let origin = AccentCheck.now
                        producer = Task { @MainActor in await feed(sink, origin: origin) }
                    }, completion: { [self] words, issue in
                        end(words: words, failure: issue == nil ? nil : "recognition")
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
                let deadline = origin + Double(frames) / 16_000
                let delay = deadline - AccentCheck.now
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay), tolerance:.milliseconds(1)) } catch { return }
                }
                guard !Task.isCancelled, result != nil else { return }
                maxLagMs = max(maxLagMs, (AccentCheck.now - deadline) * 1000)
                StreamingSpeech.enqueue(packet, sink)
            }
            stopped = AccentCheck.now
            // The 13 s feed guard used to leave only 5.28 s for the
            // longest clip. Measure the same deadline separately for each
            // file. The app still enforces 8 s from Stop on every take.
            watchdog?.cancel()
            watchdog = Task { @MainActor in
                do { try await Task.sleep(for:.seconds(10)) } catch { return }
                end(failure:"callback-timeout")
            }
            stream.finish()
        }

        private func end(words: String = "", failure: String?) {
            let finished = AccentCheck.now
            guard let continuation = result else { return }
            observed = words
            result = nil
            producer?.cancel()
            watchdog?.cancel()
            if failure != nil { stream.cancel() }
            let clip = fixture.clip
            // A partial on failure is not a final. Charge every reference word
            // as a deletion. Never remove the clip from the denominator.
            let rate = failure == nil && stopped != nil && !words.isEmpty
                ? DictationMetrics.wordErrorRate(reference: clip.reference, transcript: words) : nil
            let issue: String? = failure ?? (rate == nil ? "noScore" : nil)
            let stopMs = issue == nil ? stopped.map { (finished - $0) * 1000 } : nil
            let elapsed = (finished - started)*1000
            let waited = stopped.map { (finished - $0)*1000 }
            if issue != nil || elapsed > 13_000 {
                print("REPLAY",clip.id,issue ?? "late",stream.lastPhase,"elapsed",Int(elapsed),
                      "after Stop",Int(waited ?? -1))
            }
            let count = Double(clip.referenceWords)
            let errors = Int(((rate ?? 1) * count).rounded())
            // Negative control. Score the same output against the other turn
            // from this speaker without a second decode or persisting words.
            let swappedRate = issue == nil
                ? DictationMetrics.wordErrorRate(reference: other.reference, transcript: words) : nil
            let swappedErrors = Int(((swappedRate ?? 1) * Double(other.referenceWords)).rounded())
            continuation.resume(returning: Row(
                id: clip.id, pair: clip.pair, accent: clip.accent, pace: clip.pace,
                wpm: count * 60 / fixture.seconds, audioMs: fixture.seconds * 1000,
                referenceWords: clip.referenceWords, errors: errors, wordErrorRate: Double(errors) / count,
                swappedReferenceErrors: swappedErrors,
                firstLivePartialMs: firstPartialMs,
                firstWordCorrect: firstWord != nil && firstWord == DictationMetrics.words(clip.reference)?.first,
                previewErrors: Int(((DictationMetrics.wordErrorRate(reference: clip.reference,
                    transcript: lastPreview) ?? 1) * count).rounded()),
                reviewFlag: SpeechAgreement.review(preview:lastPreview,final:words) != nil, stopToFinalMs: stopMs,
                maxFeedLagMs: maxLagMs, failure: issue, elapsedMs:elapsed, afterStopMs:waited,
                lastPhase:stream.lastPhase,exceededOriginalDeadline:elapsed > 13_000,timing: stream.trace))
        }
    }

    private struct Summary: Encodable {
        let clips: Int
        let failed: Int
        let exact: Int
        let referenceWords: Int
        let errors: Int
        let wordErrorRate: Double
        let missingLivePartial: Int

        init(_ rows: [Row]) {
            clips = rows.count
            failed = rows.filter { $0.failure != nil }.count
            exact = rows.filter { $0.errors == 0 }.count
            referenceWords = rows.reduce(0) { $0 + $1.referenceWords }
            errors = rows.reduce(0) { $0 + $1.errors }
            wordErrorRate = Double(errors) / Double(referenceWords)
            missingLivePartial = rows.filter { $0.firstLivePartialMs == nil }.count
        }
    }

    private struct Report: Encodable {
        let version = 1
        let source = "EdAcc test, Sanabria et al., University of Edinburgh, https://doi.org/10.7488/ds/7914, CC BY-SA 4.0"
        let subset = "abdsha12345/english-asr-testsets/edacc_by_accent_15"
        let scope = "Two different utterances per speaker. Pace includes pauses. No population or causal estimates."
        let split: String
        let scoring = "Pooled word edits / reference words. Failed finals scored as empty. Timings omit missing events. First partial must precede Stop."
        let revision: String
        let precision: Bool
        let status: String
        let overall: Summary
        let swappedReferenceWordErrorRate: Double
        let slower: Summary
        let faster: Summary
        let rows: [Row]
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNNER_ENVIRONMENT"] == "github-hosted",
              let directory = env["PROSE_ACCENT_DIR"], directory.hasPrefix("/"),
              let path = env["PROSE_ACCENT_REPORT"], path.hasPrefix("/"), path.hasSuffix(".json")
        else { print("FAIL  Missing hosted runner or absolute accent check paths."); return false }
        do {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            let data = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            let clips = manifest.clips
            let holdout = manifest.split == "holdout"
            let pairs = holdout ? 12 : 8
            guard (manifest.split == nil || holdout), holdout == (env["PROSE_HOLDOUT"] == "1"),
                  manifest.revision == "ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5", clips.count == pairs*2,
                  Set(clips.map { $0.id }).count == clips.count, holdout || Set(clips.map { $0.accent }).count == 8,
                  clips.reduce(0, { $0 + $1.referenceWords }) == (holdout ? 247 : 167) else { throw Problem.manifest }
            for pair in 1...pairs {
                let group = clips.filter { $0.pair == pair }
                guard group.count == 2, group[0].accent == group[1].accent,
                      Set(group.map { $0.pace }) == Set(["slower", "faster"]) else { throw Problem.manifest }
                if holdout {
                    let speeds = group.sorted { $0.pace < $1.pace }.map { Double($0.referenceWords)*60 / $0.seconds }
                    guard speeds[0] >= speeds[1] + 20 else { throw Problem.manifest }
                }
            }
            let fixtures = try clips.map { try Fixture($0, directory: root,holdout:holdout) }
            let precision = SpeechModel.shared.precision
            do { try await SpeechModel.shared.prepare() } catch { throw Problem.model }
            var rows = [Row]()
            let compare = precision && env["PROSE_PARITY"] == "1" && env["PROSE_TEST_ENCODER"] == nil
            var observed = [String]()
            for fixture in fixtures {
                guard !Task.isCancelled else { throw Problem.cancelled }
                guard SpeechModel.shared.precision == precision else { throw Problem.model }
                guard let other = clips.first(where: {
                    $0.pair == fixture.clip.pair && $0.id != fixture.clip.id
                }) else { throw Problem.manifest }
                let take = Take(fixture, other: other)
                rows.append(await take.measure())
                if compare { observed.append(take.observed) }
            }
            if compare {
                // Run AFTER all timed calls. Reconstruct the identical mono
                // samples and compare full UTF-8, including punctuation.
                // Neither the text nor its hash leaves this fixture.
                SpeechModel.shared.unload()
                let directory = ProseAccount.folder.appendingPathComponent("Speech",isDirectory:true)
                    .appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
                let full = AsrManager(models:try AsrModels.loadLocal(from:directory,version:.v3))
                for (i,fixture) in fixtures.enumerated() {
                    var samples = [Float]()
                    for packet in fixture.packets {
                        guard let source = packet.floatChannelData?[0] else { throw Problem.audio }
                        samples.append(contentsOf:UnsafeBufferPointer(start:source,count:Int(packet.frameLength)))
                    }
                    var state = try TdtDecoderState(decoderLayers:await full.decoderLayerCount)
                    let baseline = try await full.transcribe(samples,decoderState:&state).text
                        .trimmingCharacters(in:.whitespacesAndNewlines)
                    rows[i].matchesFullWindow = rows[i].timing?.samples == samples.count &&
                        !baseline.isEmpty && baseline.utf8.elementsEqual(observed[i].utf8)
                }
                print("Original-weight full-window matches",rows.filter { $0.matchesFullWindow == true }.count,"of",rows.count)
            }
            let overall = Summary(rows)
            // A within-pair swap preserves the pooled reference denominator.
            let swappedErrors = rows.reduce(0) { $0 + $1.swappedReferenceErrors }
            let report = Report(
                split:holdout ? "holdout" : "development",
                revision: manifest.revision, precision: precision,
                status: overall.failed == 0 ? "complete" : "failedFinals", overall: overall,
                swappedReferenceWordErrorRate: Double(swappedErrors) / Double(overall.referenceWords),
                slower: Summary(rows.filter { $0.pace == "slower" }),
                faster: Summary(rows.filter { $0.pace == "faster" }), rows: rows)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: URL(fileURLWithPath: path), options: .atomic)
            print("EdAcc", report.status, "precision", precision, "clips", overall.clips,
                  "failed", overall.failed, "errors", overall.errors, "reference words", overall.referenceWords)
            return overall.failed == 0 && (!compare || rows.allSatisfy { $0.matchesFullWindow == true })
        } catch let issue as Problem {
            print("FAIL  EdAcc", issue.rawValue)
        } catch {
            print("FAIL  EdAcc fixture or report I/O")
        }
        return false
    }
}
