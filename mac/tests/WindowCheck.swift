import AVFoundation
import CoreML
import CryptoKit
import FluidAudio
import Foundation

// Separate decoder cost from microphone, preview, loading and UI. Exercise
// the same PCM through both encoders in both orders on one physical host.
// Only aggregate timings, edit counts and equality flags leave this check.
@MainActor enum WindowCheck {
    struct Manifest:Decodable { let clips:[Clip] }
    struct Clip:Decodable { let id,reference:String }
    struct Trial:Encodable {
        let name:String
        let frames,samples:Int
        let referenceWords,baselineErrors,candidateErrors:Int
        let identical:Bool
        let baselineMs,candidateMs:Double
        let candidateFirst:Bool
        let fullEmpty,shortEmpty,sameTrimmedText,sameWords:Bool
        let routedIdentical,routedEmpty:Bool
        let routedFrames,routedErrors:Int
    }
    enum Problem:Error { case missing, wrong }
    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNNER_ENVIRONMENT"] == "github-hosted", let path = env["RUNNER_TEMP"],
              let base = env["PROSE_ACCENT_DIR"], let output = env["PROSE_WINDOW_REPORT"] else { return false }
        let root = ProseAccount.folder.appendingPathComponent("Speech",isDirectory:true)
        let location = root.appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
        let temp = URL(fileURLWithPath:path)
        let clips = URL(fileURLWithPath:base)
        let now = { ProcessInfo.processInfo.systemUptime }
        do {
            // Compare each window in a fresh process. A VM may be able to
            // keep one model resident but start paging when all three run.
            if let mode = env["PROSE_ONE_WINDOW"] {
                if mode == "prepare" {
                    let original = try await AsrModels.downloadAndLoad(to:location,version:.v3,encoderPrecision:.int8)
                    _ = try await ShortEncoder.prepare(original,at:location)
                    return true
                }
                guard let n = Int(mode), [40,64,188].contains(n) else { return false }
                let manager = FileManager.default
                let folder = temp.appendingPathComponent(UUID().uuidString)
                try manager.createDirectory(at:folder,withIntermediateDirectories:false)
                defer { try? manager.removeItem(at:folder) }
                let optimized = try ShortEncoder.cache(at:location)
                for source in try manager.contentsOfDirectory(at:location,includingPropertiesForKeys:nil) {
                    let name = source.lastPathComponent
                    let model = name == "Encoder.mlmodelc" && n != 188
                        ? optimized.appendingPathComponent("Window\(n).mlmodelc") : source
                    try manager.createSymbolicLink(at:folder.appendingPathComponent(name),withDestinationURL:model)
                }
                let start = now()
                let config = AsrModels.defaultConfiguration()
                if env["PROSE_CPU_ONLY"] == "1" { config.computeUnits = .cpuOnly }
                let speech = try AsrModels.loadLocal(from:folder,version:.v3,configuration:config)
                guard speech.encoder?.modelDescription.outputDescriptionsByName["encoder"]?
                        .multiArrayConstraint?.shape.last?.intValue == n else { throw Problem.wrong }
                let engine = AsrManager(models:speech)
                print("Resident",n,"load",Int(1000*(now()-start)),"cpuOnly",config.computeUnits == .cpuOnly)
                let wav = temp.appendingPathComponent("LibriSpeech-1272-135031-0018.wav")
                let file = try AVAudioFile(forReading:wav,commonFormat:.pcmFormatFloat32,interleaved:false)
                guard file.length == 39119, let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,
                                                            frameCapacity:39119) else { throw Problem.missing }
                try file.read(into:buffer)
                guard buffer.frameLength == 39119, let input = buffer.floatChannelData?[0] else { throw Problem.wrong }
                let audio = Array(UnsafeBufferPointer(start:input,count:39119))
                for i in 0..<8 {
                    var state = try TdtDecoderState(decoderLayers:await engine.decoderLayerCount)
                    let t = now()
                    let result = try await engine.transcribe(audio,decoderState:&state)
                    let elapsed = Int((now()-t)*1000)
                    let exact = DictationMetrics.wordErrorRate(reference:"Oh no, I'm quite sure he didn't.",transcript:result.text) == 0
                    print("ONE",n,i,"took",elapsed,"exact",exact)
                    guard exact else { throw Problem.wrong }
                }
                return true
            }
            let models = try await AsrModels.downloadAndLoad(to:location,version:.v3,encoderPrecision:.int8)
            let manager = AsrManager(models:models)
            let started = now()
            let windows = try await ShortEncoder.prepare(models,at:location)
            print("Compiled original-weight graphs ms",Int((now()-started)*1000))
            let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:clips.appendingPathComponent("manifest.json")))
            let publicReading = Clip(id:"LibriSpeech-1272-135031-0018",reference:"Oh no, I'm quite sure he didn't.")
            let fast = Clip(id:"Prose-pace",reference:"I just wanted to let you know that I will send the revised drawings by noon on Tuesday.")
            var trials = [Trial]()
            var sequence = [publicReading,fast]
            sequence += [publicReading,publicReading,fast,fast,publicReading,fast,publicReading,fast]
            sequence += manifest.clips
            for (index, clip) in sequence.enumerated() {
                let folder = index < 10 ? temp : clips
                let file = try AVAudioFile(forReading:folder.appendingPathComponent(clip.id+".wav"),
                                           commonFormat:.pcmFormatFloat32,interleaved:false)
                guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
                      (1...128000).contains(Int(file.length)),
                      let buf = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))
                else { throw Problem.missing }
                try file.read(into:buf)
                guard Int64(buf.frameLength) == file.length, let p = buf.floatChannelData?[0] else { throw Problem.missing }
                let audio = Array(UnsafeBufferPointer(start:p,count:Int(buf.frameLength)))
                if clip.id == publicReading.id && audio.count != 39119 { throw Problem.wrong }
                if clip.id == fast.id && audio.count != 73561 { throw Problem.wrong }
                let window = windows.first { $0.frames == ShortEncoder.shippingFrames && ShortEncoder.fits(audio.count,frames:$0.frames) }
                func pass(_ engine:AsrManager) async throws -> (String,Double) {
                    var state = try TdtDecoderState(decoderLayers:await engine.decoderLayerCount)
                    let t = now()
                    let transcript = try await engine.transcribe(audio,decoderState:&state).text
                    return (transcript,(now()-t)*1000)
                }
                let first = (index%2) == 1
                let candidate = window?.recognizer ?? manager
                let a = try await pass(first ? candidate : manager)
                let b = try await pass(first ? manager : candidate)
                let full = first ? b : a, short = first ? a : b
                // Finish every comparison even on missing speech. Score a
                // blank as all words deleted and keep the strict failure.
                let original = full.0.trimmingCharacters(in:.whitespacesAndNewlines)
                let reduced = short.0.trimmingCharacters(in:.whitespacesAndNewlines)
                let exact = full.0.utf8.elementsEqual(short.0.utf8)
                let sameWords = DictationMetrics.words(original) == DictationMetrics.words(reduced)
                var routed = reduced
                var frames = window?.frames ?? 188
                if !exact || original.isEmpty || reduced.isEmpty {
                    // Verify the release fallback, including both engines
                    // producing no speech. No transcript leaves the runner.
                    let replay = try await ShortEncoder.recognize(audio,using:window,otherwise:manager)
                    routed = replay.words
                    frames = replay.frames
                    let repeatFull = try await pass(manager)
                    print("DISCREPANCY",clip.id,"samples",audio.count,
                          "baselineEmpty",original.isEmpty,"candidateEmpty",reduced.isEmpty,
                          "sameTrimmed",original.utf8.elementsEqual(reduced.utf8),"sameWords",sameWords,
                          "fullRepeat",repeatFull.0.utf8.elementsEqual(full.0.utf8),
                          "routedFrames",frames,"routedIdentical",original.utf8.elementsEqual(routed.utf8))
                }
                let count = clip.reference.split(whereSeparator: { $0.isWhitespace }).count
                func edits(_ text:String) -> Int {
                    Int(((DictationMetrics.wordErrorRate(reference:clip.reference,transcript:text) ?? 1)*Double(count)).rounded())
                }
                let row = Trial(name:clip.id,frames:window?.frames ?? 188,samples:audio.count,referenceWords:count,
                    baselineErrors:edits(full.0),candidateErrors:edits(short.0),identical:exact,
                    baselineMs:full.1,candidateMs:short.1,candidateFirst:first,
                    fullEmpty:original.isEmpty,shortEmpty:reduced.isEmpty,
                    sameTrimmedText:original.utf8.elementsEqual(reduced.utf8),sameWords:sameWords,
                    routedIdentical:original.utf8.elementsEqual(routed.utf8),routedEmpty:routed.isEmpty,
                    routedFrames:frames,routedErrors:edits(routed))
                trials.append(row)
                print("PAIR",index,row.name,row.frames,"baseline",Int(row.baselineMs),"short",Int(row.candidateMs),
                      "errors",row.baselineErrors,row.candidateErrors,"identical",row.identical)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(trials).write(to:URL(fileURLWithPath:output),options:.atomic)
            return trials.allSatisfy {
                $0.identical && !$0.fullEmpty && !$0.shortEmpty && $0.candidateErrors == $0.baselineErrors
            } && trials.count == 10 + manifest.clips.count
        } catch {
            print("Window check failed",String(describing:error).prefix(500))
            return false
        }
    }
}
