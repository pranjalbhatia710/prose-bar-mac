import AVFoundation
import Combine
import FluidAudio
import Foundation

// The app downloads the English model only when someone chooses it. Keep one
// decoder warm. A cancelled take retires its decoder, even if the last chunk
// is still in flight. There is no path to a server recognizer here.
@MainActor final class SpeechModel: ObservableObject {
    static let shared = SpeechModel()
    enum Phase: Equatable { case unloaded, preparing, ready, failed }
    @Published private(set) var phase = Phase.unloaded
    private var decoder: StreamingEouAsrManager?
    private var loading: Task<StreamingEouAsrManager, Error>?
    private var revision = 0
    private var leased = false
    enum Failure: Error { case busy, unavailable }

    func prepare() async throws {
        try Task.checkCancellation()
        if decoder != nil { return }
        let token = revision
        let job: Task<StreamingEouAsrManager, Error>
        if let loading { job = loading }
        else {
            phase = .preparing
            let directory = ProseAccount.folder.appendingPathComponent("Speech", isDirectory:true)
            job = Task {
                try Task.checkCancellation()
                let engine = StreamingEouAsrManager(chunkSize:.ms160, eouDebounceMs:320)
                try await engine.loadModels(to:directory)
                try Task.checkCancellation()
                return engine
            }
            loading = job
        }
        do {
            let engine = try await job.value
            guard token == revision else { throw Failure.unavailable }
            loading = nil
            decoder = engine
            phase = .ready
        } catch {
            if token == revision { loading = nil; phase = .failed }
            throw error
        }
    }

    func acquire() async throws -> StreamingEouAsrManager {
        try await prepare()
        try Task.checkCancellation()
        guard !leased, let decoder else { throw Failure.busy }
        leased = true
        return decoder
    }

    func release(_ engine: StreamingEouAsrManager, afterFailure: Bool) {
        guard decoder === engine else { return }
        leased = false
        if afterFailure { unload() }
    }

    func unload() {
        guard !leased else { return }
        revision &+= 1
        loading?.cancel()
        loading = nil
        decoder = nil
        phase = .unloaded
    }
}

@MainActor final class StreamingSpeech {
    enum Failure: Error { case device, buffer, interruption, empty }
    typealias Audio = AsyncThrowingStream<AVAudioPCMBuffer, Error>
    private let input = Audio.makeStream(bufferingPolicy:.bufferingOldest(96))
    private var device: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var work: Task<Void,Never>?
    private var decoder: StreamingEouAsrManager?
    private var stopping = false
    private var started = false
    private var closed = false
    private var last = ""
    private var done: ((String,String?) -> Void)?
    private var timeout: Task<Void,Never>?

    // Audio tap memory can be reused by Core Audio as soon as the call returns.
    nonisolated static func enqueue(_ pcm:AVAudioPCMBuffer, _ sink:Audio.Continuation) {
        let frames = pcm.frameLength
        guard frames > 0 else { return }
        guard let copy = AVAudioPCMBuffer(pcmFormat:pcm.format,frameCapacity:frames) else {
            sink.finish(throwing:Failure.buffer); return
        }
        copy.frameLength = frames
        let sources = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        let outputs = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard sources.count == outputs.count else { sink.finish(throwing:Failure.buffer); return }
        for (source,output) in zip(sources,outputs) {
            guard let src = source.mData, let dst = output.mData,
                  source.mDataByteSize >= output.mDataByteSize else {
                sink.finish(throwing:Failure.buffer); return
            }
            memcpy(dst,src,Int(output.mDataByteSize))
        }
        if case .dropped = sink.yield(copy) { sink.finish(throwing:Failure.buffer) }
    }

    private func openMicrophone() throws {
        let engine = AVAudioEngine()
        let mic = engine.inputNode
        let format = mic.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0,
              mic.inputFormat(forBus:0).sampleRate == format.sampleRate else { throw Failure.device }
        let sink = input.continuation
        let end = DispatchTime.now() + .seconds(55)
        mic.installTap(onBus:0,bufferSize:1024,format:format) { pcm,_ in
            guard DispatchTime.now() < end else { sink.finish(throwing:Failure.interruption); return }
            StreamingSpeech.enqueue(pcm,sink)
        }
        device = engine
        observer = NotificationCenter.default.addObserver(
            forName:.AVAudioEngineConfigurationChange,object:engine,queue:nil
        ) { _ in sink.finish(throwing:Failure.interruption) }
        engine.prepare()
        try engine.start()
    }

    private func closeInput() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        if let device {
            device.stop()
            device.inputNode.removeTap(onBus:0)
            self.device = nil
        }
        input.continuation.finish()
    }

    // The synthetic check uses the identical stream, decoder and EOF path.
    func start(partial:@escaping (String)->Void, level:@escaping (Double)->Void,
               fixture: ((Audio.Continuation)->Void)? = nil,
               completion:@escaping (String,String?)->Void) {
        precondition(work == nil && !closed)
        done = completion
        work = Task { @MainActor [weak self] in
            guard let self, !self.closed, !self.stopping, !Task.isCancelled else { return }
            do {
                // Never open the mic while waiting for a cold model download.
                let engine = try await SpeechModel.shared.acquire()
                guard !closed, !stopping, !Task.isCancelled else {
                    SpeechModel.shared.release(engine,afterFailure:false)
                    return
                }
                decoder = engine
                await engine.reset()
                guard !closed, !stopping, !Task.isCancelled else { return }
                started = true
                if let fixture { fixture(input.continuation) }
                else { try openMicrophone(); level(0) }
                var nextMeter = DispatchTime.now()
                for try await pcm in input.stream {
                    try Task.checkCancellation()
                    if DispatchTime.now() >= nextMeter && !stopping {
                        level(SpeechInput.meter(pcm))
                        nextMeter = DispatchTime.now() + .milliseconds(45)
                    }
                    _ = try await engine.process(audioBuffer:pcm)
                    if await engine.eouDetected { try await engine.rearm(keepTranscript:true) }
                    let text = await engine.getPartialTranscript().trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !closed else { return }
                    if !text.isEmpty && text != last {
                        last = text
                        partial(text)
                    }
                }
                try Task.checkCancellation()
                guard !closed, stopping || fixture != nil else { throw Failure.interruption }
                let text = try await engine.finish().trimmingCharacters(in:.whitespacesAndNewlines)
                await engine.reset()
                guard !text.isEmpty else { throw Failure.empty }
                complete(text,nil)
            } catch {
                guard !closed else { return }
                let message: String
                switch error {
                case Failure.device: message = "Check your microphone in Sound settings."
                case Failure.empty: message = "No final words arrived. Check the draft or try again."
                case Failure.interruption, Failure.buffer:
                    message = "Audio was interrupted. Check the last words before continuing."
                default: message = "Local speech couldn’t finish. Open Set up Prose to check the model or choose another engine."
                }
                complete(last,message)
            }
        }
    }

    func finish() {
        guard !closed, !stopping else { return }
        stopping = true
        guard started else {
            complete("", "Stopped before the microphone started.")
            return
        }
        closeInput()
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            guard let self, !closed else { return }
            complete(last,"Only a partial transcript arrived. Check the last words.")
        }
    }

    func cancel() {
        done = nil
        complete("", "Cancelled")
    }

    private func complete(_ text:String,_ issue:String?) {
        guard !closed else { return }
        closed = true
        closeInput()
        timeout?.cancel()
        work?.cancel()
        work = nil
        if let decoder { SpeechModel.shared.release(decoder,afterFailure:issue != nil) }
        decoder = nil
        let callback = done
        done = nil
        callback?(text,issue)
    }
}
