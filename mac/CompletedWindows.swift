import FluidAudio
import Foundation

/// One instance per hotkey press. A speculative pass can populate the
/// library's exact-match cache, but has no path to the preview or the
/// destination. Only the full-take pass performs final assembly.
@MainActor final class CompletedWindows {
    // One full 14.96 s window with 2 s overlap. Give the planner 720 ms
    // of lookahead. These are opportunities, never assumed boundaries.
    // Skip the fourth opportunity (54.56 s) just before the 55 s cap.
    private var next = 250_880
    private var task:Task<Void,Never>?
    private var cache:BatchWindowReuseContext?
    var isRunning:Bool { task != nil }

    nonisolated static func finalDecoder(_ models:AsrModels) -> AsrManager {
        #if PROSE_LONG_TEST
        if ProcessInfo.processInfo.environment["PROSE_SERIAL"] == "1" {
            return AsrManager(config:ASRConfig(parallelChunkConcurrency:1),models:models)
        }
        #endif
        return AsrManager(models:models)
    }

    nonisolated static func worker(_ models:AsrModels) -> AsrManager? {
        guard ShortEncoder.extended else { return nil }
        // Share immutable model objects and thus the cache's model identity,
        // but keep the worker's state separate from preview and final passes.
        return AsrManager(config:ASRConfig(parallelChunkConcurrency:1),models:models)
    }

    func offer(_ samples:[Float],worker:AsrManager,stream:StreamingEouAsrManager) {
        guard samples.count >= next, next <= 665_600, task == nil else { return }
        repeat { next += 207_360 } while next <= samples.count
        guard StreamingSpeech.hasSignal(samples) else { return }
        let context = cache ?? BatchWindowReuseContext(maximumEntries:8)
        cache = context
        task = Task(priority:.utility) { @MainActor [weak self] in
            defer { self?.task = nil }
            do {
                try await SpeechModel.shared.waitForFinalDecoder(stream)
                try Task.checkCancellation()
                await worker.setWindowHandler { window in
                    // This worker has concurrency one. The last window is
                    // still growing and would be a guaranteed cache miss.
                    // Cancel only this optional task after the last complete
                    // window is stored, before launching the mutable tail.
                    if window.index + 2 == window.windowCount {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                try Task.checkCancellation()
                var state = try TdtDecoderState(decoderLayers:await worker.decoderLayerCount)
                _ = try await worker.transcribe(samples,decoderState:&state,reuse:context)
            } catch {
                // A failed or interrupted speculative pass cannot supply
                // a final. The stock decoder runs on any cache miss.
            }
        }
    }

    func finish() async throws -> BatchWindowReuseContext? {
        // Do not race an in-flight prediction with another on the same
        // weights. Leave all changed windows and the tail to the final pass.
        if let task { await task.value }
        try Task.checkCancellation()
        return cache
    }

    func cancel() {
        task?.cancel()
        cache = nil
    }
}
