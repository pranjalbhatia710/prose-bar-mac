import AVFoundation
import FluidAudio
import Foundation

// Compiled only on hosted machines. Never inspect the user's microphone,
// documents or clipboard. Report timing and equality, never the decoded text.
@MainActor enum LongCheck {
    struct Clip:Decodable {
        let id:String
        let reference:String
        let samples:Int
    }
    enum Failure:Error { case file, configuration, incomplete }
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    static func read(_ clip:Clip, _ folder:URL) throws -> [Float] {
        let file = try AVAudioFile(forReading:folder.appendingPathComponent(clip.id+".wav"),
                                   commonFormat:.pcmFormatFloat32,interleaved:false)
        let format = file.processingFormat
        guard (1...880000).contains(clip.samples), file.length == Int64(clip.samples),
              format.channelCount == 1, format.sampleRate == 16000,
              let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(clip.samples))
        else { throw Failure.file }
        try file.read(into:buf)
        guard buf.frameLength == AVAudioFrameCount(clip.samples), let p = buf.floatChannelData?[0]
        else { throw Failure.file }
        return Array(UnsafeBufferPointer(start:p,count:clip.samples))
    }

    static func decode(_ samples:[Float],_ manager:AsrManager,_ ctx:BatchWindowReuseContext? = nil)
        async throws -> (text:String,ms:Int) {
        let started = now()
        var state = try TdtDecoderState(decoderLayers:await manager.decoderLayerCount)
        let words = try await manager.transcribe(samples,decoderState:&state,reuse:ctx).text
        return (words.trimmingCharacters(in:.whitespacesAndNewlines),Int(1000*(now()-started)))
    }

    static func check(_ clip:Clip,_ original:String,_ predicted:String) -> Bool {
        func distance(_ text:String) -> Int {
            guard let n = DictationMetrics.words(clip.reference)?.count,
                  let rate = DictationMetrics.wordErrorRate(reference:clip.reference,transcript:text)
            else { return -1 }
            return Int((rate*Double(n)).rounded())
        }
        let a = distance(original), b = distance(predicted)
        let exact = original.utf8.elementsEqual(predicted.utf8)
        let same = DictationMetrics.words(original) == DictationMetrics.words(predicted)
        let final = DictationMetrics.words(clip.reference)?.last
        let tail = final == DictationMetrics.words(predicted)?.last
        print("PARITY",clip.id,"original",a,"new",b,"same",same,"exact",exact,"end",tail)
        return !original.isEmpty && exact && same && a >= 0 && a == b
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNNER_ENVIRONMENT"] == "github-hosted", let tmp = env["RUNNER_TEMP"] else { return false }
        let directory = URL(fileURLWithPath:tmp).appendingPathComponent("passages")
        let location = ProseAccount.folder.appendingPathComponent("Speech",isDirectory:true)
            .appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
        do {
            let data = try Data(contentsOf:directory.appendingPathComponent("manifest.json"))
            let manifest = try JSONDecoder().decode([Clip].self,from:data)
            let byID = Dictionary(uniqueKeysWithValues:manifest.map { ($0.id,$0) })
            var ok = true
            let models = try await AsrModels.downloadAndLoad(to:location,version:.v3,encoderPrecision:.int8)
            let full = AsrManager(models:models)
            let mode = env["PROSE_DURATION"] ?? "paired"
            if mode == "further" {
                guard !manifest.isEmpty, manifest.count <= 32,
                      let mid = try await ShortEncoder.prepare(models,at:location,frames:[112]).first
                else { throw Failure.configuration }
                var expected = 0
                for (i,item) in manifest.enumerated() {
                    let samples = try read(item,directory)
                    guard samples.count > 78080, ShortEncoder.fits(samples.count,frames:112),
                          let count = DictationMetrics.words(item.reference)?.count else { throw Failure.file }
                    expected += count
                    let first = i%2 == 1
                    let a = try await decode(samples,first ? mid.recognizer : full)
                    let b = try await decode(samples,first ? full : mid.recognizer)
                    let old = first ? b : a, result = first ? a : b
                    print("TURN",i,item.id,samples.count,count,"baseline",old.ms,"medium",result.ms)
                    ok = check(item,old.text,result.text) && ok
                }
                print("FURTHER",manifest.count,"clips",expected,"words. Strict parity",ok)
                return ok
            }
            if mode == "reuse" {
                let worker = AsrManager(config:ASRConfig(parallelChunkConcurrency:1),models:models)
                // The worker processes windows serially and the last one is
                // still growing. End the speculative task before that decode.
                await worker.setWindowHandler { progress in
                    if progress.index + 2 == progress.windowCount {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                let ids = ["before","after","one","two","three","limit","cap"]
                for (i,id) in ids.enumerated() {
                    guard let clip = byID[id] else { throw Failure.file }
                    let samples = try read(clip,directory)
                    let ctx = BatchWindowReuseContext(maximumEntries:8)
                    let start = now()
                    for n in [250880,458240,665600,872960] where n < samples.count {
                        let prior = await ctx.statistics()
                        let done = Task {
                            do {
                                _ = try await decode(Array(samples.prefix(n)),worker,ctx)
                                return "finished"
                            } catch { return Task.isCancelled ? "cancelled" : "error" }
                        }
                        let result = await done.value
                        let after = await ctx.statistics()
                        print("PREFILL",id,n,result,"hits",after.hits-prior.hits,"misses",after.misses-prior.misses)
                    }
                    let cost = Int(1000*(now()-start))
                    let prior = await ctx.statistics()
                    let first = i%2 == 1
                    let a = try await decode(samples,full,first ? ctx : nil)
                    let b = try await decode(samples,full,first ? nil : ctx)
                    let stock = first ? b : a, proposed = first ? a : b
                    let after = await ctx.statistics()
                    print("LONG",id,"old",stock.ms,"new",proposed.ms,"before",cost,
                          "hits",after.hits-prior.hits,"misses",after.misses-prior.misses,"bytes",after.pcmBytes)
                    ok = check(clip,stock.text,proposed.text) && ok
                }
                return ok
            }
            let windows = try await ShortEncoder.prepare(models,at:location)
            guard let small = windows.first(where:{$0.frames == 64}),
                  let middle = windows.first(where:{$0.frames == 112}) else { throw Failure.configuration }
            let short = try read(byID["reply"]!,directory)
            _ = try await decode(short,small.recognizer)
            let ids = manifest.map(\.id).filter { $0.hasPrefix("mid") || $0.hasPrefix("edge") }
            let seq = ["mid0","mid0","reply","reply"] + ids + ["reply","mid0","before","mid0","reply"]
            for (i,id) in seq.enumerated() {
                guard let clip = byID[id] else { throw Failure.file }
                let samples = try read(clip,directory)
                let window = windows.first { ShortEncoder.fits(samples.count,frames:$0.frames) }
                let candidate = window?.recognizer ?? full
                let first = i%2 == 1
                let a = try await decode(samples,first ? candidate : full)
                let b = try await decode(samples,first ? full : candidate)
                let baseline = first ? b : a, result = first ? a : b
                print("DURATION",i,id,samples.count,window?.frames ?? 188,"old",baseline.ms,"new",result.ms)
                ok = check(clip,baseline.text,result.text) && ok
            }
            return ok && middle.frames == 112
        } catch {
            print("FAIL duration",String(describing:type(of:error)),(error as? Failure).map(String.init(describing:)) ?? "")
            return false
        }
    }
}
