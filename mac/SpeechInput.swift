import AVFoundation
import Foundation
import Speech

/// Call start, finish and cancel on the main thread. Cancellation is silent.
final class SpeechInput: NSObject, SFSpeechRecognizerDelegate {
    // A run owns its callbacks. Queued work checks identity on the main queue
    // so a permission dialog or late result cannot revive a previous recording.
    private final class Run {
        let partial: (String) -> Void
        let level: (Double) -> Void
        let completion: (String, String?) -> Void
        var vocabulary = [String]()
        var modern = false
        var streaming = false
        var modernCancel: (() -> Void)?
        var modernFinish: (() -> Void)?
        var recognizer: SFSpeechRecognizer?
        var task: SFSpeechRecognitionTask?
        var engine: AVAudioEngine?
        var audio: AudioFeed?
        var configurationObserver: NSObjectProtocol?
        var finishing = false
        var text = ""

        init(_ partial: @escaping (String) -> Void, _ level: @escaping (Double) -> Void,
             _ completion: @escaping (String, String?) -> Void) {
            self.partial = partial
            self.level = level
            self.completion = completion
        }

        func stopAudio() {
            if let observer = configurationObserver {
                NotificationCenter.default.removeObserver(observer)
                configurationObserver = nil
            }
            if let engine {
                engine.stop()
                engine.inputNode.removeTap(onBus: 0)
                self.engine = nil
            }
            audio?.end()
            audio = nil
        }
    }

    // The audio tap can still have a buffer in flight during removal. Serialize
    // endAudio with append without making the tap wait for the main thread.
    private final class AudioFeed {
        let request = SFSpeechAudioBufferRecognitionRequest()
        private let lock = NSLock()
        private var open = true
        // Stop accepting buffers even if menu tracking or a busy UI thread
        // delays the main-loop timeout that tears down the audio engine.
        private let deadline = DispatchTime.now() + .seconds(55)

        func append(_ buffer: AVAudioPCMBuffer) -> Bool {
            guard lock.try() else { return false }
            defer { lock.unlock() }
            guard open, DispatchTime.now() < deadline else { return false }
            request.append(buffer)
            return true
        }

        func end() {
            lock.lock()
            open = false
            lock.unlock()
            request.endAudio()
        }
    }

    private var current: Run?
    // The hosted film needs the counters for this exact take. Live
    // microphone runs never populate these fields.
    private(set) var fixtureTiming:StreamingSpeech.FinalTrace?

    deinit { cancel() }

    static func finalIssue(text:String?, failed:Bool) -> String? {
        if failed { return "Recognition ended with an error. Check the last words." }
        guard let text, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            return "Only a partial transcript arrived. Check the last words."
        }
        return nil
    }
    func start(vocabulary:[String] = [], modern:Bool = false, streaming:Bool = false,
               fixture: ((StreamingSpeech.Audio.Continuation)->Void)? = nil,
               partial: @escaping (String) -> Void, level: @escaping (Double) -> Void,
               completion: @escaping (String, String?) -> Void) {
        cancel()
        fixtureTiming = nil
        let run = Run(partial, level, completion)
        run.modern = modern
        run.streaming = streaming
        run.vocabulary = vocabulary
        current = run
        if let fixture {
            // Pacing the disposable speech fixture must never open the microphone.
            guard streaming else { complete("The local speech engine is required."); return }
            DispatchQueue.main.async { [weak self,weak run] in
                guard let self, let run, self.current === run else { return }
                self.beginStream(run,fixture:fixture)
            }
            return
        }
        if streaming {
            requestMicrophone(for:run)
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self, weak run] status in
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.current === run else { return }
                guard status == .authorized else {
                    self.complete("Allow Prose in System Settings → Privacy & Security → Speech Recognition.")
                    return
                }
                self.requestMicrophone(for: run)
            }
        }
    }

    private func requestMicrophone(for run: Run) {
        if !run.modern && !run.streaming {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier:"en-US")),
                  recognizer.supportsOnDeviceRecognition else {
                complete("On-device US English dictation is unavailable. Check Dictation in System Settings → Keyboard.")
                return
            }
            run.recognizer = recognizer
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self, weak run] granted in
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.current === run else { return }
                guard granted else {
                    self.complete("Allow Prose in System Settings → Privacy & Security → Microphone.")
                    return
                }
                if run.streaming {
                    self.beginStream(run)
                } else {
                    self.capture(run)
                }
            }
        }
    }

    @MainActor private func beginStream(_ run: Run, fixture: ((StreamingSpeech.Audio.Continuation)->Void)? = nil) {
        let stream = StreamingSpeech()
        let testing = fixture != nil
        run.modernCancel = { stream.cancel() }
        run.modernFinish = { stream.finish() }
        stream.start(partial:{ [weak self, weak run] words in
            guard let self, let run, self.current === run else { return }
            run.text = words
            run.partial(words)
        }, level:run.level, fixture:fixture, completion:{ [weak self, weak run, weak stream] words, issue in
            guard let self, let run, self.current === run else { return }
            if testing && issue == nil { self.fixtureTiming = stream?.trace }
            if !words.isEmpty { run.text = words }
            self.complete(issue ?? Self.finalIssue(text:words,failed:false))
        })
    }

    private func capture(_ run: Run) {
        if #available(macOS 26.0,*), run.modern {
            let engine = ModernSpeech()
            run.modernCancel = { engine.cancel() }
            run.modernFinish = { engine.finish() }
            engine.start(vocabulary:run.vocabulary,partial:{ [weak self,weak run] value in
                guard let self, let run, self.current === run, !value.isEmpty else { return }
                run.text = value
                run.partial(value)
            },level:run.level,completion:{ [weak self,weak run] text,issue in
                guard let self, let run, self.current === run else { return }
                if !text.isEmpty { run.text = text }
                self.complete(issue ?? Self.finalIssue(text:text,failed:false))
            })
            return
        }
        guard let recognizer = run.recognizer, recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            complete("On-device dictation is unavailable right now. Try again later.")
            return
        }
        recognizer.delegate = self
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0,
              format.channelCount > 0, format.sampleRate == hardware.sampleRate else {
            complete("Choose a working microphone in System Settings → Sound → Input.")
            return
        }

        let audio = AudioFeed()
        audio.request.requiresOnDeviceRecognition = true
        audio.request.shouldReportPartialResults = true
        audio.request.addsPunctuation = true
        audio.request.taskHint = .dictation
        audio.request.contextualStrings = run.vocabulary
        run.audio = audio
        run.task = recognizer.recognitionTask(with: audio.request) { [weak self, weak run] result, error in
            let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let final = result?.isFinal == true
            let failed = error != nil
            let errorCode = (error as NSError?)?.code ?? 0
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.current === run else { return }
                if let text, !text.isEmpty { run.text = text }
                if failed && !final && !run.finishing {
                    self.complete(run.text.isEmpty
                        ? "Couldn’t transcribe audio on this Mac. Check your microphone and try again."
                        : "Dictation stopped early. Check the last few words.")
                } else if failed && !final {
                    self.complete(run.text.isEmpty ? "No final words heard (\(errorCode)). Try speaking closer to the mic." :
                                  "Dictation stopped before the final result. Check your words.")
                } else if final {
                    self.complete(Self.finalIssue(text:text,failed:failed))
                } else if !run.finishing, let text, !text.isEmpty {
                    run.partial(text)
                }
            }
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak run] buffer, _ in
            guard audio.append(buffer) else { return }
            let value = SpeechInput.meter(buffer)
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.current === run, !run.finishing else { return }
                run.level(value)
            }
        }
        run.engine = engine
        run.configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak run] _ in
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.current === run, !run.finishing,
                      run.engine?.isRunning == false else { return }
                self.complete("The audio input changed. Check your microphone and start again.")
            }
        }
        do {
            engine.prepare()
            try engine.start()
            run.level(0)
        } catch {
            complete("Couldn’t start the microphone. Check System Settings → Sound → Input and try again.")
        }
    }

    // Both recognizers map all-channel RMS from −60…0 dBFS to 0…1.
    static func meter(_ buffer: AVAudioPCMBuffer) -> Double {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0, let data = buffer.floatChannelData else { return 0 }
        // Each pointer starts at its channel's first sample. The frame step
        // is one for planar audio and the channel count for interleaved audio.
        let stride = buffer.stride
        var power = 0.0
        for channel in 0..<channels {
            let samples = data[channel]
            for frame in 0..<frames {
                let sample = Double(samples[frame * stride])
                power += sample * sample
            }
        }
        let rms = sqrt(power / Double(frames * channels))
        guard rms.isFinite, rms > 0 else { return 0 }
        return min(1, max(0, 1 + 20 * log10(rms) / 60))
    }

    func speechRecognizer(_ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        guard !available else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let run = self.current, run.recognizer === speechRecognizer,
                  !run.finishing else { return }
            self.complete("On-device dictation became unavailable. Check the last few words.")
        }
    }

    func finish() {
        guard let run = current, !run.finishing else { return }
        run.finishing = true
        if let finish = run.modernFinish { finish(); return }
        guard run.task != nil else {
            complete("Start again when the permission prompts are complete.")
            return
        }
        run.stopAudio()
        // A final callback normally arrives after endAudio. Keep a usable
        // partial even if the recognizer stalls or returns an empty result.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak run] in
            guard let self, let run, self.current === run else { return }
            self.complete("Only a partial transcript arrived. Check the last words.")
        }
        run.level(0)
    }

    private func complete(_ message: String?) {
        guard let run = current else { return }
        cancel()
        run.completion(run.text, message ?? (run.text.isEmpty ? "No speech detected. Try again." : nil))
    }

    func cancel() {
        guard let run = current else { return }
        current = nil
        run.modernCancel?()
        run.recognizer?.delegate = nil
        run.stopAudio()
        run.task?.cancel()
    }
}
