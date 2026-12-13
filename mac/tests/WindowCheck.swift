import AVFoundation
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
    }
    enum Problem:Error { case missing, empty, wrong }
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
                let window = windows.first { ShortEncoder.fits(audio.count,frames:$0.frames) }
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
                guard !full.0.isEmpty, !short.0.isEmpty else { throw Problem.empty }
                let count = clip.reference.split(whereSeparator: { $0.isWhitespace }).count
                func edits(_ text:String) -> Int {
                    Int(((DictationMetrics.wordErrorRate(reference:clip.reference,transcript:text) ?? 1)*Double(count)).rounded())
                }
                let row = Trial(name:clip.id,frames:window?.frames ?? 188,samples:audio.count,referenceWords:count,
                    baselineErrors:edits(full.0),candidateErrors:edits(short.0),identical:full.0.utf8.elementsEqual(short.0.utf8),
                    baselineMs:full.1,candidateMs:short.1,candidateFirst:first)
                trials.append(row)
                print("PAIR",index,row.name,row.frames,"baseline",Int(row.baselineMs),"short",Int(row.candidateMs),
                      "errors",row.baselineErrors,row.candidateErrors,"identical",row.identical)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(trials).write(to:URL(fileURLWithPath:output),options:.atomic)
            return trials.allSatisfy { $0.candidateErrors <= $0.baselineErrors } && trials.count == 10 + manifest.clips.count
        } catch {
            print("Window check failed",String(describing:error).prefix(500))
            return false
        }
    }
}
