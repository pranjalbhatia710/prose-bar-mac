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

    static func prepare(_ models:AsrModels, at root:URL) async throws -> [Window] {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent("ShortWindows") else {
            throw Problem.resources
        }
        let manager = FileManager.default
        let weights = root.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        let folder = root.deletingLastPathComponent().appendingPathComponent("ProseWindows-v1")
        let missing = frames.filter { !manager.fileExists(atPath:folder.appendingPathComponent("Window\($0).mlmodelc").path) }
        if !missing.isEmpty {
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
                if try hash(copy) == weightDigest {
                    try manager.removeItem(at:copy)
                    try manager.linkItem(at:weights,to:copy)
                }
                try Task.checkCancellation()
                let target = folder.appendingPathComponent("Window\(n).mlmodelc")
                try manager.moveItem(at:compiled,to:target)
            }
        }
        return try frames.map { n in
            try Task.checkCancellation()
            let encoder = try MLModel(contentsOf:folder.appendingPathComponent("Window\(n).mlmodelc"),
                                      configuration:models.configuration)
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
    }
}
