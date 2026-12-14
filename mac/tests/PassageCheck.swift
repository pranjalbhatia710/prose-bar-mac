import AVFoundation
import CryptoKit
import FluidAudio
import Foundation

// The release and control builds run this fixture only on an explicitly
// requested GitHub-hosted check, without asking for microphone access.
// Read all samples, including the last incomplete packet. Keep the 8 s
// application watchdog and use a separate guard for the paced feeder.
@MainActor enum PassageCheck {
    private struct Clip:Decodable {
        let id,reference:String
        let samples:Int
        let sha256:String
    }
    private struct Trial:Encodable {
        let id,sha256:String
        let samples:Int
        let feedMs,lagMs:Double
        let firstLiveMs,stopToFinalMs:Double?
        let timing:StreamingSpeech.FinalTrace?
        let failed:Bool
        var equalUTF8 = false
        var equalWords = false
        var endIntact = false
        var referenceWords = 0
        var originalErrors = -1
        var errors = -1
    }
    private enum Problem:Error { case configuration, fixture, empty, timeout }
    private static var now:Double { ProcessInfo.processInfo.systemUptime }

    private static func input(_ row:Clip,_ directory:URL) throws -> ([AVAudioPCMBuffer],[Float]) {
        guard row.id.range(of:#"^[a-z0-9]+$"#,options:.regularExpression) != nil,
              (1...880000).contains(row.samples), row.sha256.count == 64 else { throw Problem.fixture }
        let source = directory.appendingPathComponent(row.id+".wav")
        let bytes = try Data(contentsOf:source)
        guard bytes.count == 44+2*row.samples,
              SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined() == row.sha256
        else { throw Problem.fixture }
        let file = try AVAudioFile(forReading:source,
                                   commonFormat:.pcmFormatFloat32,interleaved:false)
        let format = file.processingFormat
        guard format.channelCount == 1, format.sampleRate == 16000, Int64(row.samples) == file.length
        else { throw Problem.fixture }
        var packets = [AVAudioPCMBuffer](), samples = [Float]()
        while samples.count < row.samples {
            let size = AVAudioFrameCount(min(row.samples-samples.count,320))
            guard let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:size) else { throw Problem.fixture }
            try file.read(into:buf)
            guard buf.frameLength == size, let ptr = buf.floatChannelData?[0] else { throw Problem.fixture }
            samples.append(contentsOf:UnsafeBufferPointer(start:ptr,count:Int(size)))
            packets.append(buf)
        }
        return (packets,samples)
    }

    // Only the pinned uncut public reading used by this hosted film.
    // Never pass its expected text to either recognizer.
    static func filmInput(_ root:URL) throws -> (text:String,packets:[AVAudioPCMBuffer]) {
        guard ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else {
            throw Problem.configuration
        }
        let folder = root.appendingPathComponent("passages")
        let items = try JSONDecoder().decode([Clip].self,
            from:Data(contentsOf:folder.appendingPathComponent("manifest.json")))
        guard let clip = items.first(where:{ $0.id == "book0" }), clip.samples == 292640,
              clip.sha256 == "f91fae94e75d6e831eede05bff930beab5300cfc484a806ea196df2d6f219e19"
        else { throw Problem.fixture }
        return (clip.reference,try input(clip,folder).0)
    }

    static func verifyFilm(_ text:String,_ packets:[AVAudioPCMBuffer],_ reference:String) async throws -> Int {
        let pair = try await SpeechModel.shared.acquire(installedOnly:true)
        defer { SpeechModel.shared.release(pair.stream,afterFailure:false) }
        guard let full = pair.finalPass else { throw Problem.configuration }
        try await SpeechModel.shared.waitForFinalDecoder(pair.stream)
        var samples = [Float]()
        for packet in packets {
            guard let p = packet.floatChannelData?[0] else { throw Problem.fixture }
            samples.append(contentsOf:UnsafeBufferPointer(start:p,count:Int(packet.frameLength)))
        }
        var state = try TdtDecoderState(decoderLayers:await full.decoderLayerCount)
        let original = try await full.transcribe(samples,decoderState:&state).text
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard samples.count == 292640, !text.isEmpty, original.utf8.elementsEqual(text.utf8),
              let n = DictationMetrics.words(reference)?.count, n == 43,
              let rate = DictationMetrics.wordErrorRate(reference:reference,transcript:text)
        else { throw Problem.fixture }
        return Int((rate*Double(n)).rounded())
    }

    private static func play(_ row:Clip,_ packets:[AVAudioPCMBuffer]) async throws -> (Trial,String) {
        let speech = StreamingSpeech()
        var feed:Task<Void,Never>?, guardTask:Task<Void,Never>?
        var first:Double?, origin:Double?, stop:Double?, lag = 0.0
        let start = now
        var continuation:CheckedContinuation<(String,String?,Double),Error>?
        let (text,issue,end):(String,String?,Double) = try await withCheckedThrowingContinuation { promise in
            continuation = promise
            guardTask = Task { @MainActor in
                do { try await Task.sleep(for:.seconds(Double(row.samples)/16000+14)) } catch { return }
                guard let waiter = continuation else { return }
                continuation = nil
                feed?.cancel()
                speech.cancel()
                waiter.resume(throwing:Problem.timeout)
            }
            speech.start(partial:{ _ in
                if first == nil && stop == nil { first = now }
            },level:{ _ in },fixture:{ sink in
                feed = Task { @MainActor in
                    let clock = now
                    origin = clock
                    var count = 0
                    for packet in packets {
                        count += Int(packet.frameLength)
                        let due = clock + Double(count)/16000
                        let wait = due-now
                        if wait > 0 {
                            do { try await Task.sleep(for:.seconds(wait),tolerance:.milliseconds(1)) } catch { return }
                        }
                        guard !Task.isCancelled, continuation != nil else { return }
                        lag = max(lag,now-due)
                        StreamingSpeech.enqueue(packet,sink)
                    }
                    stop = now
                    speech.finish()
                }
            },completion:{ value,problem in
                guard let waiter = continuation else { return }
                continuation = nil
                guardTask?.cancel()
                feed?.cancel()
                waiter.resume(returning:(value,problem,now))
            })
        }
        let row = Trial(id:row.id,sha256:row.sha256,samples:row.samples,
            feedMs:1000*((stop ?? end)-(origin ?? start)),lagMs:1000*lag,
            firstLiveMs:first.map { 1000*($0-start) },stopToFinalMs:stop.map { 1000*(end-$0) },
            timing:speech.trace,failed:issue != nil || text.isEmpty || stop == nil)
        return (row,row.failed ? "" : text)
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNNER_ENVIRONMENT"] == "github-hosted", let tmp = env["RUNNER_TEMP"],
              env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac",
              let output = env["PROSE_PASSAGES"], SpeechModel.shared.precision else { return false }
        let folder = URL(fileURLWithPath:tmp).appendingPathComponent("passages")
        let model = SpeechModel.shared
        do {
            let items = try JSONDecoder().decode([Clip].self,
                from:Data(contentsOf:folder.appendingPathComponent("manifest.json")))
            let clips = Dictionary(grouping:items,by:\.id)
            var sequence = ["reply","mid0","mid1","mid2","mid3","reply","before","after","book0","one",
                            "two","three","limit","cap","mid0","reply"]
            #if PROSE_LONG_TEST
            if env["PROSE_SWITCHES"] == "1" {
                sequence = ["mid0","cap","mid0","reply","two","reply","mid0","cap","mid0"]
            }
            if env["PROSE_FACTORS"] == "1" {
                sequence = ["reply","mid0","mid2","reply","near","two","past","cap","reply"]
            }
            if let first = env["PROSE_FIRST_CLIP"], ["mid0","mid2"].contains(first) {
                sequence = [first]
            }
            #endif
            guard clips.values.allSatisfy({$0.count == 1}), sequence.allSatisfy({ clips[$0] != nil })
            else { throw Problem.fixture }
            var rows = [Trial](), words = [String]()
            try await model.prepare()
            for id in sequence {
                guard let clip = clips[id]?.first else { throw Problem.fixture }
                if model.phase != .ready { try await model.prepare(installedOnly:true) }
                let (row,text) = try await play(clip,input(clip,folder).0)
                rows.append(row)
                words.append(text)
                let t = row.timing
                print("PACED",id,"n",t?.samples ?? -1,"frames",t?.encoderFrames ?? -1,
                    "first",Int(row.firstLiveMs ?? -1),"lag",Int(row.lagMs),
                    "stop",Int(row.stopToFinalMs ?? -1),"drain",Int(t?.drainMs ?? -1),
                    "setup",Int(t?.setupMs ?? -1),"decode",Int(t?.decodeMs ?? -1),
                    "hits",t?.reusedWindows ?? 0,"misses",t?.uncachedWindows ?? 0,"failed",row.failed)
                fflush(stdout)
            }
            // Replay after all timing. Retire the preview and any specialized
            // graph first. Neither the baseline nor the live recognizer can
            // see a reference. A missing final counts as all deletions.
            model.unload()
            let directory = ProseAccount.folder.appendingPathComponent("Speech",isDirectory:true)
                .appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
            let full = AsrManager(models:try AsrModels.loadLocal(from:directory,version:.v3))
            for (i,id) in sequence.enumerated() {
                guard let clip = clips[id]?.first else { throw Problem.fixture }
                let pcm = try input(clip,folder).1
                var state = try TdtDecoderState(decoderLayers:await full.decoderLayerCount)
                let before = try await full.transcribe(pcm,decoderState:&state).text
                    .trimmingCharacters(in:.whitespacesAndNewlines)
                guard let reference = DictationMetrics.words(clip.reference), !reference.isEmpty, !before.isEmpty,
                      let old = DictationMetrics.wordErrorRate(reference:clip.reference,transcript:before),
                      let new = DictationMetrics.wordErrorRate(reference:clip.reference,transcript:words[i])
                else { throw Problem.empty }
                rows[i].equalUTF8 = before.utf8.elementsEqual(words[i].utf8)
                rows[i].equalWords = DictationMetrics.words(before) == DictationMetrics.words(words[i])
                rows[i].endIntact = DictationMetrics.words(words[i])?.last == reference.last
                rows[i].referenceWords = reference.count
                rows[i].originalErrors = Int((old*Double(reference.count)).rounded())
                rows[i].errors = Int((new*Double(reference.count)).rounded())
                print("COMPARE",id,"raw",rows[i].equalUTF8,"words",rows[i].equalWords,
                      "baseline",rows[i].originalErrors,"errors",rows[i].errors,"end",rows[i].endIntact)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys,.prettyPrinted]
            try encoder.encode(rows).write(to:URL(fileURLWithPath:output),options:.atomic)
            return rows.allSatisfy {
                !$0.failed && $0.timing?.samples == $0.samples && $0.equalUTF8 && $0.equalWords &&
                    $0.originalErrors == $0.errors && ($0.samples < 238400 || $0.endIntact)
            }
        } catch {
            print("FAIL  Passage",String(describing:type(of:error)),
                  (error as? Problem).map { String(describing:$0) } ?? "decoder or I/O")
            return false
        }
    }
}
