import AVFoundation
import Combine
import FluidAudio
import class FluidAudio.AudioConverter
import Foundation
#if PROSE_TIMING_BUILD
import CoreML
#endif

// The app downloads the English model only when someone chooses it. Keep one
// decoder warm. A cancelled take retires its decoder, even if the last chunk
// is still in flight. There is no path to a server recognizer here.
@MainActor final class SpeechModel: ObservableObject {
    static let shared = SpeechModel()
    enum Phase: Equatable { case unloaded, preparing, ready, failed }
    @Published private(set) var phase = Phase.unloaded
    struct Engines {
        let stream: StreamingEouAsrManager
        // A take leases this struct by value. An upgrade can replace the
        // installed managers without changing the snapshot already in use.
        var finalPass: AsrManager?
        var prefixPass: AsrManager?
        var compact: ShortEncoder.Windows?
        var pendingUpgrade: AsrModels?
    }
    private var engines: Engines?
    private var loading: Task<Engines, Error>?
    private var loadingFromDisk = false
    private var warming: Task<Void,Never>?
    private var waitingTakes = 0
    // Keep only the last encoder size and a scheduling hint for this load.
    // An expensive silent prediction can still be running at Stop. The
    // actual decoder and its audio must never depend on this decision.
    private(set) var previousLength:Int?
    // A first take can end just past 4.88 s. A second silent full-model
    // call then competes with the user's final. Wait for a real timing
    // from this load before doing optional work on a change of length.
    private(set) var canPredictFull = false
    nonisolated static func shouldPrimeReply(after frames:Int?, withinBudget:Bool) -> Bool {
        frames == 188 && withinBudget
    }
    nonisolated static func allowsFullWarmup(after frames:Int, seconds:Double) -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        return frames == 64 ? seconds < 0.5 : frames == 188 && seconds < 1.0
    }
    func observedFinal(_ frames:Int, seconds:Double) {
        previousLength = frames
        canPredictFull = Self.allowsFullWarmup(after:frames,seconds:seconds)
    }
    private var folder:URL { ProseAccount.folder.appendingPathComponent("Speech",isDirectory:true) }
    private(set) var precision = false
    private var revision = 0
    private var leased = false
    enum Failure: Error { case busy, unavailable }

    // A preference belongs to the whole take. Never change a recognizer
    // half way through a recording or silently download the larger model.
    func configure(precision wanted: Bool) {
        guard precision != wanted, !leased else { return }
        unload()
        precision = wanted
    }

    // Setup is the only path allowed to fetch weights. Starting Prose or
    // taking a second dictation after Escape only opens installed files.
    private nonisolated static func openFinal(_ directory:URL) async throws -> (AsrManager,AsrManager?,ShortEncoder.Windows?,AsrModels?) {
        let location = directory.appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
        guard AsrModels.modelsExist(at:location,version:.v3) else { throw Failure.unavailable }
        try Task.checkCancellation()
        let models = try AsrModels.loadLocal(from:location,version:.v3)
        try Task.checkCancellation()
        let window = try await ShortEncoder.available(models,at:location,allowBuild:false)
        let pending = window == nil
        let active = window?.sharedFull ?? models
        return (CompletedWindows.finalDecoder(active),CompletedWindows.worker(active),window,pending ? models : nil)
    }

    private nonisolated static func openPreview(_ directory:URL) async throws -> StreamingEouAsrManager {
        let engine = StreamingEouAsrManager(chunkSize:.ms320,eouDebounceMs:320)
        let location = directory.appendingPathComponent(Repo.parakeetEou320.folderName,isDirectory:true)
        try await engine.loadModels(from:location)
        try Task.checkCancellation()
        await engine.injectSilence(0.64)
        try await engine.processBufferedAudio()
        await engine.reset()
        return engine
    }

    // This test is deliberately conservative. Never take audio before
    // permission, during a network install, or without both local engines.
    var canBufferStartup:Bool {
        guard engines == nil, precision, !leased, loading == nil || loadingFromDisk else { return false }
        let root = folder
        let stream = root.appendingPathComponent(Repo.parakeetEou320.folderName,isDirectory:true)
        let tdt = root.appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
        return ModelNames.ParakeetEOU.requiredModels.allSatisfy {
            FileManager.default.fileExists(atPath:stream.appendingPathComponent($0).path)
        } && AsrModels.modelsExist(at:tdt,version:.v3)
    }

    // Exercise the final decoder outside the first spoken take. Synthetic
    // silence has private state and no transcript can be published from it.
    nonisolated static func warm(_ manager:AsrManager) async throws {
        try Task.checkCancellation()
        var state = try TdtDecoderState(decoderLayers:await manager.decoderLayerCount)
        _ = try await manager.transcribe([Float](repeating:0,count:24_000),decoderState:&state)
        try Task.checkCancellation()
    }

    func prepare(installedOnly:Bool = false, preheat:Bool = true) async throws {
        try Task.checkCancellation()
        if engines != nil { return }
        let token = revision
        let job: Task<Engines, Error>
        if let loading { job = loading }
        else {
            phase = .preparing
            let directory = folder
            let wantsFinalPass = precision
            loadingFromDisk = installedOnly
            job = Task {
                try Task.checkCancellation()
                if installedOnly {
                    guard wantsFinalPass else { throw Failure.unavailable }
                    async let live = Self.openPreview(directory)
                    let (final,prefix,window,pending) = try await Self.openFinal(directory)
                    return try await Engines(stream:live,finalPass:final,prefixPass:prefix,compact:window,pendingUpgrade:pending)
                }
                #if PROSE_TIMING_BUILD
                let size: StreamingChunkSize = TimingVariant.small ? .ms160 : .ms320
                #else
                let size: StreamingChunkSize = .ms320
                #endif
                let engine = StreamingEouAsrManager(chunkSize:size, eouDebounceMs:320)
                try await engine.loadModels(to:directory)
                try Task.checkCancellation()
                // A 320 ms hop needs a complete 10,080-sample first window.
                // Run that prediction at setup or launch, before a microphone
                // is leased. Reset all tokens and context before a real take.
                await engine.injectSilence(0.64)
                try await engine.processBufferedAudio()
                await engine.reset()
                try Task.checkCancellation()
                var finalPass: AsrManager?
                var prefixPass: AsrManager?
                var compact: ShortEncoder.Windows?
                if wantsFinalPass {
                    #if PROSE_TIMING_BUILD
                    let test = ProcessInfo.processInfo.environment["PROSE_COMPARE_FINAL"] ?? "standard"
                    let version: AsrModelVersion
                    switch test {
                    case "compact": version = .tdtCtc110m
                    case "phonon2": version = .phonon2
                    case "phonon25": version = .phonon25
                    case "bark": version = .bark3
                    default: version = .v3
                    }
                    let encoding: ParakeetEncoderPrecision = test == "linear" ? .int8V2 : .int8
                    let configuration = AsrModels.defaultConfiguration()
                    if test == "cpu" { configuration.computeUnits = .cpuOnly }
                    let location = directory.appendingPathComponent(
                        AsrModels.defaultCacheDirectory(for:version).lastPathComponent, isDirectory:true)
                    let models = try await AsrModels.downloadAndLoad(to:location,configuration:configuration,
                                                                      version:version,encoderPrecision:encoding)
                    #else
                    let location = directory.appendingPathComponent(
                        AsrModels.defaultCacheDirectory(for:.v3).lastPathComponent, isDirectory:true)
                    let environment = ProcessInfo.processInfo.environment
                    let compareV2 = CommandLine.arguments.contains("--accent-check") &&
                        environment["RUNNER_ENVIRONMENT"] == "github-hosted" &&
                        environment["PROSE_TEST_ENCODER"] == "v2" && environment["PROSE_HOLDOUT"] != "1"
                    let encoding:ParakeetEncoderPrecision = compareV2 ? .int8V2 : .int8
                    if compareV2 { print("Development-only comparison",encoding.rawValue) }
                    let models = try await AsrModels.downloadAndLoad(to:location, version:.v3, encoderPrecision:encoding)
                    #endif
                    try Task.checkCancellation()
                    finalPass = CompletedWindows.finalDecoder(models)
                    #if PROSE_TIMING_BUILD
                    print("Encoder windows",models.encoderLadder.map(\.seconds))
                    if TimingVariant.preheat, let manager = finalPass {
                        let clock = ProcessInfo.processInfo.systemUptime
                        try await Self.warm(manager)
                        print("TDT silence preheat ms",Int(1000*(ProcessInfo.processInfo.systemUptime-clock)))
                    }
                    #else
                    if !compareV2 {
                        compact = try await ShortEncoder.available(models,at:location,allowBuild:true)
                        let active = compact?.sharedFull ?? models
                        prefixPass = CompletedWindows.worker(active)
                        if compact?.sharedFull != nil { finalPass = CompletedWindows.finalDecoder(active) }
                    }
                    if preheat, let manager = finalPass {
                        #if PROSE_LONG_TEST
                        let policy = ShortEncoder.policy
                        let preparing = ProcessInfo.processInfo.systemUptime
                        if policy == "combined" && compact?.sharedFull == nil { throw Failure.unavailable }
                        if ["prime","triple","combined","pair","candidate"].contains(policy) {
                            try await Self.warm(manager)
                            if let medium = compact?.medium { try await Self.warm(medium.recognizer) }
                        }
                        print("WARM",policy,"extra preparation ms",Int(1000*(ProcessInfo.processInfo.systemUptime-preparing)))
                        #else
                        // Warm both shapes before the first dictation. The
                        // short shape, usually needed first, goes last.
                        // An optional preflight must never disable speech.
                        if compact != nil {
                            do { try await Self.warm(manager) }
                            catch { try Task.checkCancellation() }
                        }
                        #endif
                        if let short = compact {
                            do { try await Self.warm(short.short.recognizer) }
                            catch {
                                try Task.checkCancellation()
                                compact = nil
                                try await Self.warm(manager)
                            }
                        } else { try await Self.warm(manager) }
                        // A first install can spend a minute fetching the
                        // second model. Prime the actual preview path again
                        // at the end of setup, including overlapping hops.
                        try Task.checkCancellation()
                        await engine.injectSilence(1.28)
                        try await engine.processBufferedAudio()
                        await engine.reset()
                    }
                    #endif
                }
                return Engines(stream:engine, finalPass:finalPass, prefixPass:prefixPass, compact:compact)
            }
            loading = job
        }
        do {
            let engine = try await job.value
            guard token == revision else { throw Failure.unavailable }
            loading = nil
            engines = engine
            phase = .ready
        } catch {
            if token == revision { loading = nil; phase = .failed }
            throw error
        }
    }

    // The input source can get a hotkey during launch. Open both local
    // engines first. Keep an optional silent prediction out of the shared
    // load task, so it cannot delay the first live words or trip the input
    // watchdog. The fixture can park that prediction just before it starts.
    func prepareAtLaunch(beforeWarm:(@MainActor () async throws -> Void)? = nil) async {
        let token = revision
        guard precision, engines == nil else { return }
        do { try await prepare(installedOnly:true,preheat:false) }
        catch { return }
        // When upgrading an existing install, compiling the optional shape
        // must not hold the shared load task or a running take's warm-up
        // fence. The leased pair is a snapshot and never changes mid-take.
        if token == revision, let models = engines?.pendingUpgrade {
            engines?.pendingUpgrade = nil
            let location = folder.appendingPathComponent(Repo.parakeetV3.folderName,isDirectory:true)
            let window = try? await ShortEncoder.available(models,at:location,allowBuild:true)
            guard token == revision else { return }
            if let window {
                engines?.compact = window
                if let shared = window.sharedFull {
                    engines?.finalPass = CompletedWindows.finalDecoder(shared)
                    engines?.prefixPass = CompletedWindows.worker(shared)
                }
            }
        }
        guard token == revision, !Task.isCancelled, !leased, waitingTakes == 0,
              warming == nil, let manager = engines?.finalPass else { return }
        let reply = engines?.compact?.short.recognizer
        let prediction = Task { @MainActor in
            do {
                try await beforeWarm?()
                try Task.checkCancellation()
                do { try await Self.warm(manager) }
                catch { try Task.checkCancellation() }
                if let reply {
                    try Task.checkCancellation()
                    try await Self.warm(reply)
                }
            } catch { /* A real take can cancel this optional warm-up. */ }
        }
        warming = prediction
        await prediction.value
        if token == revision { warming = nil }
    }

    func acquire(installedOnly:Bool = false) async throws -> Engines {
        waitingTakes += 1
        defer { waitingTakes -= 1 }
        warming?.cancel()
        try await prepare(installedOnly:installedOnly,preheat:false)
        try Task.checkCancellation()
        guard !leased, let engines else { throw Failure.busy }
        leased = true
        return engines
    }

    func waitForFinalDecoder(_ stream:StreamingEouAsrManager) async throws {
        // Core ML may have started work before cancellation. Never share a
        // decoder with a still-running inference, even on an immediate Stop.
        if let warming { await warming.value }
        try Task.checkCancellation()
        guard leased, engines?.stream === stream else { throw Failure.unavailable }
    }

    func release(_ engine: StreamingEouAsrManager, afterFailure: Bool) {
        guard engines?.stream === engine else { return }
        leased = false
        if afterFailure { unload() }
    }

    func unload() {
        guard !leased else { return }
        previousLength = nil
        canPredictFull = false
        revision &+= 1
        warming?.cancel()
        warming = nil
        loading?.cancel()
        loading = nil
        engines = nil
        phase = .unloaded
    }
}

@MainActor final class StreamingSpeech {
    enum Failure: Error { case device, buffer, interruption, empty }
    typealias Audio = AsyncThrowingStream<AVAudioPCMBuffer, Error>
    // Covers four seconds of normal microphone packets even during a local
    // model reload. Exhaustion fails the whole take instead of clipping it.
    private let input = Audio.makeStream(bufferingPolicy:.bufferingOldest(384))
    private var device: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var work: Task<Void,Never>?
    private var decoder: StreamingEouAsrManager?
    private var checksCompleteTake = false
    private var stopping = false
    private var started = false
    private var closed = false
    private var last = ""
    private var done: ((String,String?) -> Void)?
    private var timeout: Task<Void,Never>?
    private var startupLimit: Task<Void,Never>?
    private var latencyActivity: NSObjectProtocol?
    // Per-take stage boundaries used by the hosted speech checks. No
    // samples, transcript or app identifier are stored in these counters.
    private var stopRequested:TimeInterval?
    private let completedWindows = CompletedWindows()
    struct FinalTrace: Encodable {
        let samples,encoderFrames:Int
        let drainMs,setupMs,decodeMs:Double
        let reusedWindows,uncachedWindows:Int
        let replyProbeMs,fullProbeMs:Double?
    }
    private(set) var trace:FinalTrace?
    private(set) var lastPhase = "input"

    // The full-take recognizer already needs mono 16 kHz PCM. Reuse those
    // exact samples for live words and only cross to the streaming actor
    // when a prediction is possible. One hop of left context is already in
    // the engine. The final recognizer still gets every sample at Stop.
    struct PreviewPackets {
        private let format = AVAudioFormat(standardFormatWithSampleRate:16_000,channels:1)
        private let hop = StreamingChunkSize.ms320.shiftSamples
        private var due = StreamingChunkSize.ms320.chunkSamples - StreamingChunkSize.ms320.shiftSamples
        private(set) var sent = 0
        mutating func drain(_ take:[Float]) throws -> AVAudioPCMBuffer? {
            guard take.count >= due else { return nil }
            let n = take.count - sent
            guard let format, n > 0, n <= 57*16_000,
                  let packet = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),
                  let channel = packet.floatChannelData?[0] else { throw Failure.buffer }
            packet.frameLength = AVAudioFrameCount(n)
            let offset = sent
            take.withUnsafeBufferPointer { samples in
                if let p = samples.baseAddress { channel.update(from:p.advanced(by:offset),count:n) }
            }
            sent = take.count
            repeat { due += hop } while due <= sent
            return packet
        }
    }

    // One click in an otherwise silent take should never enlist a second
    // decoder to guess words. This is a small energy guard, not a voice ID.
    // Count 10 ms blocks, after removing any constant microphone offset.
    nonisolated static func hasSignal(_ samples:[Float]) -> Bool {
        guard samples.count >= 1600 else { return false }
        var active = 0
        for offset in stride(from:0,through:samples.count-160,by:160) {
            var sum = 0.0, power = 0.0
            for i in offset..<(offset+160) {
                let v = Double(samples[i])
                guard v.isFinite else { return false }
                sum += v
                power += v*v
            }
            if power - sum*sum/160 > 160 * 0.000001 { active += 1 }
        }
        return active >= 4
    }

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

    private func openMicrophone(level:@escaping (Double)->Void) throws {
        let engine = AVAudioEngine()
        let mic = engine.inputNode
        let format = mic.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0,
              mic.inputFormat(forBus:0).sampleRate == format.sampleRate else { throw Failure.device }
        let sink = input.continuation
        let end = DispatchTime.now() + .seconds(55)
        mic.installTap(onBus:0,bufferSize:1024,format:format) { [weak self] pcm,_ in
            guard DispatchTime.now() < end else { sink.finish(throwing:Failure.interruption); return }
            StreamingSpeech.enqueue(pcm,sink)
            let energy = SpeechInput.meter(pcm)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, !self.stopping else { return }
                level(energy)
            }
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

    private func startInput(fixture:((Audio.Continuation)->Void)?, level:@escaping (Double)->Void) throws {
        guard !started, !closed, !stopping, !Task.isCancelled else { throw Failure.interruption }
        latencyActivity = ProcessInfo.processInfo.beginActivity(
            options:[.userInitiatedAllowingIdleSystemSleep,.latencyCritical],reason:"Process live dictation")
        started = true
        if let fixture {
            // Match a real input opening. A slow first model prediction
            // says nothing about whether capture itself began on time.
            level(0)
            fixture(input.continuation)
        } else {
            // SpeechInput has already checked the microphone permission.
            try openMicrophone(level:level)
            level(0)
        }
    }

    // The synthetic check uses the identical stream, decoder and EOF path.
    func start(partial:@escaping (String)->Void, level:@escaping (Double)->Void,
               fixture: ((Audio.Continuation)->Void)? = nil,
               completion:@escaping (String,String?)->Void) {
        precondition(work == nil && !closed)
        done = completion
        work = Task(priority:.userInitiated) { @MainActor [weak self] in
            guard let self, !self.closed, !self.stopping, !Task.isCancelled else { return }
            do {
                let local = fixture == nil || CommandLine.arguments.contains("--resume-check")
                if local && SpeechModel.shared.canBufferStartup {
                    checksCompleteTake = true
                    try startInput(fixture:fixture,level:level)
                    startupLimit = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for:.seconds(4)) } catch { return }
                        guard let self, !closed, decoder == nil, !stopping else { return }
                        complete("","Speech is still starting. This take was discarded. Try again when ready.")
                    }
                }
                let pair = try await SpeechModel.shared.acquire(installedOnly:local)
                let engine = pair.stream
                startupLimit?.cancel()
                guard !closed, !Task.isCancelled else {
                    SpeechModel.shared.release(engine,afterFailure:false)
                    return
                }
                decoder = engine
                checksCompleteTake = pair.finalPass != nil
                // Preparation resets the stream after priming. Every successful
                // or empty take resets it before release, and an interrupted
                // take retires its engine. Do not rebuild its caches a second
                // time between the hotkey and the first microphone buffer.
                if !started { try startInput(fixture:fixture,level:level) }
                // The causal encoder needs left context. Without it a speaker
                // who starts immediately can lose the first word. Warm only
                // the streaming decoder while incoming microphone audio queues.
                #if PROSE_TIMING_BUILD
                await engine.injectSilence(TimingVariant.padding)
                #else
                await engine.injectSilence(0.32)
                #endif
                try await engine.processBufferedAudio()
                var nextMeter = DispatchTime.now()
                let converter = pair.finalPass == nil ? nil : AudioConverter()
                var take = [Float]()
                var preview = PreviewPackets()
                let checkPreview = fixture != nil && CommandLine.arguments.contains("--stream-check")
                for try await pcm in input.stream {
                    try Task.checkCancellation()
                    if fixture != nil && DispatchTime.now() >= nextMeter && !stopping {
                        level(SpeechInput.meter(pcm))
                        nextMeter = DispatchTime.now() + .milliseconds(45)
                    }
                    var livePacket = pcm
                    if let converter {
                        let mono = try converter.resampleBuffer(pcm)
                        guard take.count + mono.count <= 16_000 * 57 else { throw Failure.buffer }
                        take.append(contentsOf:mono)
                        // After Stop only the full-take decoder supplies the final.
                        // Drain every queued sample into it, without making that
                        // result wait behind preview frames nobody will see.
                        if stopping { continue }
                        completedWindows.anticipate(take,pair:pair,previous:SpeechModel.shared.previousLength)
                        if let worker = pair.prefixPass {
                            completedWindows.offer(take,worker:worker,stream:engine)
                        }
                        #if !PROSE_TIMING_BUILD
                        guard let batch = try preview.drain(take) else { continue }
                        livePacket = batch
                        #endif
                    }
                    let predictionStart = checkPreview ? ProcessInfo.processInfo.systemUptime : 0
                    _ = try await engine.process(audioBuffer:livePacket)
                    if await engine.eouDetected { try await engine.rearm(keepTranscript:true) }
                    let text = await engine.getPartialTranscript().trimmingCharacters(in:.whitespacesAndNewlines)
                    if checkPreview {
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - predictionStart > 0.005 || text != last {
                            print("Preview frame",take.count/16,"ms, spent",Int(1000*(now-predictionStart)),
                                  "ms, text length",text.count,"after Stop",stopping)
                        }
                    }
                    guard !closed else { return }
                    if !(stopping && checksCompleteTake) && !text.isEmpty && text != last {
                        last = text
                        partial(text)
                    }
                }
                try Task.checkCancellation()
                guard !closed, stopping || fixture != nil else { throw Failure.interruption }
                try Task.checkCancellation()
                let text:String
                if let finalPass = pair.finalPass {
                    let drained = ProcessInfo.processInfo.systemUptime
                    if fixture != nil { lastPhase = "drained" }
                    // A blank *partial* must not discard audio before the
                    // independent model hears it. Reject empty/quiet takes
                    // before inference, and never submit a partial as final.
                    guard Self.hasSignal(take) else { last = ""; throw Failure.empty }
                    #if PROSE_TIMING_BUILD
                    let beforeReset = ProcessInfo.processInfo.systemUptime
                    #endif
                    await engine.reset()
                    try await SpeechModel.shared.waitForFinalDecoder(engine)
                    let cache = try await completedWindows.finish()
                    let initial = fixture == nil ? nil : await cache?.statistics()
                    let beforeDecode = ProcessInfo.processInfo.systemUptime
                    if fixture != nil { lastPhase = "decode" }
                    let result = try await ShortEncoder.recognize(take,using:pair.compact?.select(take.count),
                                                                  otherwise:finalPass,reuse:cache)
                    let elapsed = ProcessInfo.processInfo.systemUptime-beforeDecode
                    if let stopRequested, fixture != nil {
                        let current = await cache?.statistics()
                        lastPhase = "decoded"
                        trace = FinalTrace(samples:take.count,encoderFrames:result.frames,
                            drainMs:1000*(drained-stopRequested),setupMs:1000*(beforeDecode-drained),
                            decodeMs:1000*elapsed,
                            reusedWindows:(current?.hits ?? 0)-(initial?.hits ?? 0),
                            uncachedWindows:(current?.misses ?? 0)-(initial?.misses ?? 0),
                            replyProbeMs:completedWindows.replyProbeMs,fullProbeMs:completedWindows.fullProbeMs)
                    }
                    #if PROSE_TIMING_BUILD
                    if TimingVariant.trace {
                        print("TDT PCM ms",take.count/16,"reset ms",Int(1000*(beforeDecode-beforeReset)),
                              "decode ms",Int(1000*(ProcessInfo.processInfo.systemUptime-beforeDecode)))
                    }
                    #endif
                    try Task.checkCancellation()
                    SpeechModel.shared.observedFinal(result.frames,seconds:elapsed)
                    text = result.words
                    take.removeAll(keepingCapacity:false)
                } else {
                    // Supply missing lookahead without waiting for more
                    // samples after Stop. Include the work in measured latency.
                    await engine.injectSilence(0.32)
                    try await engine.processBufferedAudio()
                    text = try await engine.finish().trimmingCharacters(in:.whitespacesAndNewlines)
                    await engine.reset()
                }
                try Task.checkCancellation()
                guard !text.isEmpty else { throw Failure.empty }
                complete(text,nil)
            } catch {
                guard !closed else { return }
                if fixture != nil && ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
                    print("Fixture recognition failure",String(describing:type(of:error)),
                          (error as? Failure).map { String(describing:$0) } ?? "decoder")
                }
                let message: String
                switch error {
                case Failure.device: message = "Check your microphone in Sound settings."
                case Failure.empty: message = "No final words arrived. Check the draft or try again."
                case Failure.interruption, Failure.buffer:
                    message = "Audio was interrupted. Check the last words before continuing."
                default: message = "Local speech couldn’t finish. Open Set up Prose to check the model or choose another engine."
                }
                if case Failure.empty = error {
                    if let decoder { await decoder.reset() }
                    guard !closed else { return }
                    // Silence and invalid PCM can bypass finish(). Do not
                    // lease a still-busy worker to the following take.
                    complete(last,message,reusable:!completedWindows.isRunning)
                } else {
                    complete(last,message)
                }
            }
        }
    }

    func finish() {
        guard !closed, !stopping else { return }
        stopRequested = ProcessInfo.processInfo.systemUptime
        stopping = true
        guard started else {
            complete("", "Stopped before the microphone started.")
            return
        }
        closeInput()
        // A CPU-only Mac can need more than four seconds to check a take.
        // This is only a watchdog. Deliver on completion, never on a timer.
        let deadline = checksCompleteTake ? 8 : 4
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(deadline)) } catch { return }
            guard let self, !closed else { return }
            lastPhase = "app-timeout-" + lastPhase
            if ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" {
                print("Recognition deadline",lastPhase,"worker busy",completedWindows.isRunning)
            }
            complete(last,"Only a partial transcript arrived. Check the last words.")
        }
    }

    func cancel() {
        done = nil
        complete("", "Cancelled")
    }

    private func complete(_ text:String,_ issue:String?,reusable:Bool = false) {
        guard !closed else { return }
        closed = true
        completedWindows.cancel()
        if let latencyActivity {
            ProcessInfo.processInfo.endActivity(latencyActivity)
            self.latencyActivity = nil
        }
        closeInput()
        startupLimit?.cancel()
        timeout?.cancel()
        work?.cancel()
        work = nil
        if let decoder { SpeechModel.shared.release(decoder,afterFailure:issue != nil && !reusable) }
        decoder = nil
        let callback = done
        done = nil
        callback?(text,issue)
    }
}
