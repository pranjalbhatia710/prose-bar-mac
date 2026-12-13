import CoreML
import CryptoKit
import FluidAudio
import Foundation

// The source has 188 time positions. These graphs preserve the learned
// weights, mel frontend and token decoder. Only padded positions are omitted.
// Keep at least three complete 80 ms frames for rounding and convolution
// context. Longer takes follow the original full-window path unchanged.
enum ShortEncoder {
    #if PROSE_WINDOW_TEST
    static let frames = [40,64]
    #elseif PROSE_LONG_TEST
    static let frames = [64,112]
    #else
    // Keep one compact encoder plus the complete model. The third
    // resident graph caused timeouts after a long recording.
    static let frames = [64]
    #endif
    static let shippingFrames = 64
    static let mediumFrames = 112
    #if PROSE_LONG_TEST
    // The AppKit test host supplies no policy. Exercise the same
    // candidate as the paced comparison on that build.
    static let policy = ProcessInfo.processInfo.environment["PROSE_DURATION"] ?? "candidate"
    static let anticipate = ["lead","wider","candidate"].contains(policy)
    #else
    static let anticipate = true
    #endif

    // An experiment can run the exact old routing on the same VM. The
    // installed app ignores these switches, even for hosted fixtures.
    static var extended:Bool {
        #if PROSE_LONG_TEST
        return ProcessInfo.processInfo.environment["PROSE_DURATION"] != "prior"
        #else
        return true
        #endif
    }
    static let weightDigest = "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"
    enum Problem:Error { case weights, schema, resources }
    static func fits(_ samples:Int, frames:Int) -> Bool {
        samples > 0 && self.frames.contains(frames) && samples <= (frames-3)*1280
    }

    private static func hash(_ url:URL) throws -> String {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let bytes = try handle.read(upToCount:1<<20), !bytes.isEmpty {
            try Task.checkCancellation()
            digest.update(data:bytes)
        }
        return digest.finalize().map { String(format:"%02x",$0) }.joined()
    }

    struct Window {
        let frames:Int
        let recognizer:AsrManager
    }

    // Download/repair replaces the original weight file. Use its identity
    // in the cache key so a retired entry cannot disable a fresh install.
    static func cache(at root:URL) throws -> URL {
        let weights = root.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        let info = try FileManager.default.attributesOfItem(atPath:weights.path)
        guard let inode = info[.systemFileNumber] as? NSNumber,
              let device = info[.systemNumber] as? NSNumber else { throw Problem.weights }
        return root.deletingLastPathComponent().appendingPathComponent("ProseWindows-v1-\(device)-\(inode)")
    }

    static func prepare(_ models:AsrModels, at root:URL, allowBuild:Bool = true, frames:[Int] = ShortEncoder.frames) async throws -> [Window] {
        let built = try await load(models,at:root,allowBuild:allowBuild,frames:frames,combined:false)
        return zip(frames,built).map { Window(frames:$0,recognizer:AsrManager(models:$1)) }
    }

    private static func load(_ models:AsrModels, at root:URL, allowBuild:Bool, frames:[Int],
                             combined:Bool) async throws -> [AsrModels] {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent("ShortWindows") else {
            throw Problem.resources
        }
        let manager = FileManager.default
        let weights = root.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        let folder = try cache(at:root)
        let resources = combined ? ["Shared1"] : frames.map { String($0) }
        let missing = resources.filter { !manager.fileExists(atPath:folder.appendingPathComponent("Window\($0).mlmodelc").path) }
        if !missing.isEmpty {
            guard allowBuild, manager.fileExists(atPath:assets.appendingPathComponent("Manifest.json").path) else {
                throw Problem.resources
            }
            guard try hash(weights) == weightDigest else { throw Problem.weights }
            try manager.createDirectory(at:folder,withIntermediateDirectories:true)
            let tmp = folder.appendingPathComponent(UUID().uuidString)
            let package = tmp.appendingPathComponent("Window.mlpackage")
            let files = package.appendingPathComponent("Data/com.apple.CoreML")
            try manager.createDirectory(at:files.appendingPathComponent("weights"),withIntermediateDirectories:true)
            defer { try? manager.removeItem(at:tmp) }
            try manager.copyItem(at:assets.appendingPathComponent("Manifest.json"),
                                 to:package.appendingPathComponent("Manifest.json"))
            try manager.linkItem(at:weights,to:files.appendingPathComponent("weights/weight.bin"))
            for n in missing {
                try Task.checkCancellation()
                let graph = try Data(contentsOf:assets.appendingPathComponent("Encoder\(n).mlmodel"))
                try graph.write(to:files.appendingPathComponent("model.mlmodel"),options:.atomic)
                let compiled = try await MLModel.compileModel(at:package)
                defer { try? manager.removeItem(at:compiled) }
                let copy = compiled.appendingPathComponent("weights/weight.bin")
                // Share the original file only when the compiler preserves every byte.
                guard try hash(copy) == weightDigest else { throw Problem.weights }
                try manager.removeItem(at:copy)
                try manager.linkItem(at:weights,to:copy)
                try Task.checkCancellation()
                let target = folder.appendingPathComponent("Window\(n).mlmodelc")
                try manager.moveItem(at:compiled,to:target)
            }
        }
        return try frames.map { n in
            try Task.checkCancellation()
            let name = combined ? "Shared1" : String(n)
            let location = folder.appendingPathComponent("Window\(name).mlmodelc")
            // Refuse a stale window if a model repair replaced the source file.
            let linked = location.appendingPathComponent("weights/weight.bin")
            let original = try manager.attributesOfItem(atPath:weights.path)
            let cached = try manager.attributesOfItem(atPath:linked.path)
            guard let file = original[.systemFileNumber] as? NSNumber,
                  let disk = original[.systemNumber] as? NSNumber,
                  file == cached[.systemFileNumber] as? NSNumber,
                  disk == cached[.systemNumber] as? NSNumber else { throw Problem.weights }
            let configuration:MLModelConfiguration
            if combined {
                guard #available(macOS 15.0,*) else { throw Problem.schema }
                configuration = MLModelConfiguration()
                configuration.computeUnits = models.configuration.computeUnits
                configuration.functionName = "enc_\(n)"
            } else { configuration = models.configuration }
            let encoder = try MLModel(contentsOf:location,configuration:configuration)
            let input = encoder.modelDescription.inputDescriptionsByName["mel"]?.multiArrayConstraint?.shape
            let output = encoder.modelDescription.outputDescriptionsByName["encoder"]?.multiArrayConstraint?.shape
            guard input?.map(\.intValue) == [1,128,1501], output?.map(\.intValue) == [1,1024,n] else {
                throw Problem.schema
            }
            let reduced = AsrModels(encoder:encoder,preprocessor:models.preprocessor,
                decoder:models.decoder,joint:models.joint,ctcHead:models.ctcHead,
                configuration:models.configuration,vocabulary:models.vocabulary,version:models.version)
            return reduced
        }
    }

    struct Windows {
        let short:Window
        let medium:Window?
        var sharedFull:AsrModels?
        func select(_ count:Int) -> Window? {
            if fits(count,frames:short.frames) { return short }
            guard let medium, fits(count,frames:medium.frames) else { return nil }
            return medium
        }
    }

    static func available(_ models:AsrModels, at root:URL, allowBuild:Bool) async throws -> Windows? {
        #if PROSE_TIMING_BUILD
        return nil
        #else
        do {
            #if PROSE_LONG_TEST
            if ProcessInfo.processInfo.environment["PROSE_DURATION"] == "whole" { return nil }
            if ["pair","lead","candidate"].contains(policy) {
                guard let one = try await prepare(models,at:root,allowBuild:allowBuild,
                                                  frames:[shippingFrames]).first else { return nil }
                return Windows(short:one,medium:nil)
            }
            if ProcessInfo.processInfo.environment["PROSE_DURATION"] == "combined" {
                let pack = try await load(models,at:root,allowBuild:allowBuild,frames:[64,112,188],combined:true)
                return Windows(short:Window(frames:64,recognizer:AsrManager(models:pack[0])),
                               medium:Window(frames:112,recognizer:AsrManager(models:pack[1])),sharedFull:pack[2])
            }
            if ["steady","prime","wider"].contains(policy) {
                guard let one = try await prepare(models,at:root,allowBuild:allowBuild,
                                                  frames:[mediumFrames]).first else { return nil }
                return Windows(short:one,medium:nil)
            }
            #endif
            guard let short = try await prepare(models,at:root,allowBuild:allowBuild,
                                                frames:[shippingFrames]).first else { return nil }
            let medium:Window?
            if extended && frames.contains(mediumFrames) {
                medium = try? await prepare(models,at:root,allowBuild:allowBuild,frames:[mediumFrames]).first
                try Task.checkCancellation()
            } else { medium = nil }
            return Windows(short:short,medium:medium)
        } catch {
            try Task.checkCancellation()
            // A model revision, an unsupported compiler or a read-only
            // cache must leave ordinary full-length transcription usable.
            return nil
        }
        #endif
    }

    static func recognize(_ samples:[Float], using compact:Window?, otherwise full:AsrManager,
                          reuse:BatchWindowReuseContext? = nil)
        async throws -> (words:String,frames:Int) {
        func decode(_ manager:AsrManager,context:BatchWindowReuseContext? = nil) async throws -> String {
            try Task.checkCancellation()
            var state = try TdtDecoderState(decoderLayers:await manager.decoderLayerCount)
            let words = try await manager.transcribe(samples,decoderState:&state,reuse:context).text
            try Task.checkCancellation()
            return words.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        return try await route(samples.count,frames:compact?.frames,short:{
            guard let compact else { throw Problem.resources }
            return try await decode(compact.recognizer)
        },original:{ try await decode(full,context:reuse) })
    }

    static func route(_ count:Int,frames:Int?,short:() async throws -> String,original:() async throws -> String)
        async throws -> (words:String,frames:Int) {
        try Task.checkCancellation()
        if let frames, fits(count,frames:frames) {
            do {
                let text = try await short()
                try Task.checkCancellation()
                if !text.isEmpty { return (text,frames) }
            } catch {
                try Task.checkCancellation()
            }
        }
        // Always replay the original samples with fresh state on failure.
        try Task.checkCancellation()
        return (try await original(),188)
    }
}
