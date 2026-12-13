import CoreML
import CryptoKit
import FluidAudio
import Foundation

// The source has 188 time positions. These graphs preserve the learned
// weights, mel frontend and token decoder. Only padded positions are omitted.
// Keep at least three complete 80 ms frames for rounding and convolution
// context. Longer takes follow the original full-window path unchanged.
enum ShortEncoder {
    static let frames = [40,72]
    static let shippingFrames = 40
    static func shape(for count:Int) -> Int {
        frames.first { fits(count,frames:$0) } ?? 188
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

    static func prepare(_ models:AsrModels, at root:URL, allowBuild:Bool = true) async throws -> [Window] {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent("ShortWindows") else {
            throw Problem.resources
        }
        let manager = FileManager.default
        let weights = root.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        let folder = try cache(at:root)
        let missing = frames.filter { !manager.fileExists(atPath:folder.appendingPathComponent("Window\($0).mlmodelc").path) }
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
        return try frames.map { try load($0,using:models,root:root) }
    }

    private static func load(_ n:Int,using models:AsrModels,root:URL) throws -> Window {
        try Task.checkCancellation()
        if n == 188 {
            return Window(frames:n,recognizer:AsrManager(models:try AsrModels.loadLocal(from:root,version:.v3)))
        }
        let manager = FileManager.default
        let weights = root.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        let folder = try cache(at:root)
        let location = folder.appendingPathComponent("Window\(n).mlmodelc")
        // Refuse a stale window if a model repair replaced the source file.
        let linked = location.appendingPathComponent("weights/weight.bin")
        let original = try manager.attributesOfItem(atPath:weights.path)
        let cached = try manager.attributesOfItem(atPath:linked.path)
        guard let file = original[.systemFileNumber] as? NSNumber,
              let disk = original[.systemNumber] as? NSNumber,
              file == cached[.systemFileNumber] as? NSNumber,
              disk == cached[.systemNumber] as? NSNumber else { throw Problem.weights }
        let encoder = try MLModel(contentsOf:location,configuration:models.configuration)
        let input = encoder.modelDescription.inputDescriptionsByName["mel"]?.multiArrayConstraint?.shape
        let output = encoder.modelDescription.outputDescriptionsByName["encoder"]?.multiArrayConstraint?.shape
        guard input?.map(\.intValue) == [1,128,1501], output?.map(\.intValue) == [1,1024,n] else {
            throw Problem.schema
        }
        let reduced = AsrModels(encoder:encoder,preprocessor:models.preprocessor,
            decoder:models.decoder,joint:models.joint,ctcHead:models.ctcHead,
            configuration:models.configuration,vocabulary:models.vocabulary,version:models.version)
        return Window(frames:n,recognizer:AsrManager(models:reduced))
    }

    // The VM struggled to keep three active models resident. Keep the
    // common short shape hot and use just one slot for all longer takes.
    // This actor only opens verified on-disk models. It has no audio input.
    actor Wider {
        private let root:URL
        private let layers:AsrModels
        private var current:Window?

        init(_ medium:Window,models:AsrModels,root:URL) {
            self.root = root
            current = medium
            // Carry the shared layers without retaining the full encoder.
            layers = AsrModels(encoder:nil,preprocessor:models.preprocessor,decoder:models.decoder,
                joint:models.joint,ctcHead:models.ctcHead,configuration:models.configuration,
                vocabulary:models.vocabulary,version:models.version)
        }

        func open(_ n:Int) throws -> AsrManager {
            try Task.checkCancellation()
            guard n == 72 || n == 188 else { throw Problem.schema }
            if let current, current.frames == n { return current.recognizer }
            current = nil
            let replacement = try ShortEncoder.load(n,using:layers,root:root)
            try Task.checkCancellation()
            current = replacement
            return replacement.recognizer
        }
    }

    struct Decoder {
        let first: AsrManager
        let wider: Wider?

        init(full:AsrManager) {
            first = full
            wider = nil
        }

        init(short:Window,medium:Window,models:AsrModels,root:URL) {
            first = short.recognizer
            wider = Wider(medium,models:models,root:root)
        }

        func recognize(_ samples:[Float], originalOnly:Bool = false) async throws -> (words:String,frames:Int) {
            func decode(_ manager:AsrManager) async throws -> String {
                try Task.checkCancellation()
                var state = try TdtDecoderState(decoderLayers:await manager.decoderLayerCount)
                let words = try await manager.transcribe(samples,decoderState:&state).text
                try Task.checkCancellation()
                return words.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            guard let wider else { return (try await decode(first),188) }
            let n = originalOnly ? 188 : shape(for:samples.count)
            return try await route(samples.count,frames:n,short:{
                if n == shippingFrames { return try await decode(first) }
                return try await decode(wider.open(n))
            },original:{ try await decode(wider.open(188)) })
        }
    }

    static func available(_ models:AsrModels, at root:URL, allowBuild:Bool) async throws -> Decoder? {
        #if PROSE_TIMING_BUILD
        return nil
        #else
        do {
            let windows = try await prepare(models,at:root,allowBuild:allowBuild)
            guard windows.map(\.frames) == [40,72] else { throw Problem.schema }
            return Decoder(short:windows[0],medium:windows[1],models:models,root:root)
        } catch {
            try Task.checkCancellation()
            // A model revision, an unsupported compiler or a read-only
            // cache must leave ordinary full-length transcription usable.
            return nil
        }
        #endif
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
