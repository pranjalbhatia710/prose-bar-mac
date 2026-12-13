import AppKit
import AVFoundation
import SwiftUI

// A recording of our own native content view. Never request system screen
// recording permission, query another app or read the global pasteboard.
@MainActor final class ViewRecorder {
    struct Frame:Encodable { let file:String; let ms:Int; let scene:String }
    struct Recording:Encodable {
        let passed:Bool
        let source:String
        let label:String
        let frames:[Frame]
        let elapsedMs:Int
        let voiceStartMs:Int?
        let voiceStopMs:Int?
        let latency:DictationMetrics.ResultTime?
        let decoder:StreamingSpeech.FinalTrace?
    }
    private let view:NSView
    private let folder:URL
    private let label:String
    private var frames = [Frame]()
    private var began = 0.0
    private var lastData:Data?
    private var lastExtent = NSSize.zero
    private var lastFile = ""
    private var task:Task<Void,Never>?
    private var failure:Error?
    private var samples = 0
    private var voiceStartMs:Int?
    private var voiceStopMs:Int?
    var latency:DictationMetrics.ResultTime?
    var decoder:StreamingSpeech.FinalTrace?
    func startReading() { voiceStartMs = Int(1000*(now-began)) }
    func stopReading() { voiceStopMs = Int(1000*(now-began)) }
    var scene:String
    var now:Double { ProcessInfo.processInfo.systemUptime }
    init(window:NSWindow,root:URL,name:String,label:String,scene:String) throws {
        guard let content = window.contentView else { throw PadCheck.Failure("No window content") }
        view = content
        folder = root.appendingPathComponent(name,isDirectory:true)
        self.label = label
        self.scene = scene
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    func start() {
        began = now
        task = Task { @MainActor [weak self] in
            let activity = ProcessInfo.processInfo.beginActivity(
                options:[.userInitiatedAllowingIdleSystemSleep,.latencyCritical],
                reason:"Sample Prose's own animated views at the clocked presentation time")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var tick = 0
            while let self, !Task.isCancelled {
                do {
                    guard self.now - self.began < 45 else { throw PadCheck.Failure("Recording timeout") }
                    try autoreleasepool { try self.capture() }
                    tick = max(tick+1,Int((self.now-self.began)*60)+1)
                    try await Task.sleep(for:.seconds(max(0.001,self.began+Double(tick)/60-self.now)),
                                         tolerance:.milliseconds(1))
                } catch {
                    if !Task.isCancelled { self.failure = error }
                    break
                }
            }
        }
    }
    func cancel() { task?.cancel(); task = nil }
    private func capture() throws {
        samples += 1
        let instant = Int(1000*(now-began))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in:bounds) else {
            throw PadCheck.Failure("Could not allocate app image")
        }
        view.cacheDisplay(in:bounds,to:bitmap)
        // Static approval screens and unchanged text need a timestamp,
        // not a new PNG compression on the main actor at each refresh.
        let size = NSSize(width:CGFloat(bitmap.pixelsWide),height:CGFloat(bitmap.pixelsHigh))
        let pixels:Data?
        if !bitmap.isPlanar, let base = bitmap.bitmapData {
            pixels = Data(bytes:base,count:bitmap.bytesPerRow*bitmap.pixelsHigh)
        } else { pixels = nil }
        if pixels == nil || size != lastExtent || lastData != pixels {
            guard let png = bitmap.representation(using:.png,properties:[:]) else {
                throw PadCheck.Failure("Could not serialize native window")
            }
            lastFile = String(format:"frame-%05d.png",frames.count)
            try png.write(to:folder.appendingPathComponent(lastFile))
            lastData = pixels
            lastExtent = size
        }
        if frames.last?.file != lastFile || frames.last?.scene != scene {
            frames.append(Frame(file:lastFile,ms:instant,scene:scene))
        }
    }
    func finish() throws {
        cancel()
        if let failure { throw failure }
        let report = Recording(passed:true,source:"Time-stamped AppKit content-view capture on a hosted Apple silicon Mac. Scripted controls. No microphone, user data, external editor, desktop capture or cloud inference.",
                               label:label,frames:frames,elapsedMs:Int(1000*(now-began)),voiceStartMs:voiceStartMs,
                               voiceStopMs:voiceStopMs,latency:latency,decoder:decoder)
        try JSONEncoder().encode(report).write(to:folder.appendingPathComponent("frames.json"))
        print("Recorded",folder.lastPathComponent,frames.count,"frame changes,",samples,"samples,",report.elapsedMs,"ms")
    }
}

@MainActor enum FilmCheck {
    // A controlled pair of transcript callbacks exercises the actual
    // floating review. No decoder measurement and no external field here.
    private static func compare(_ root:URL) async throws {
        let board = NSPasteboard.withUniqueName()
        let state = BarState(pasteboard:board)
        let panel = BarPanel(model:state,fullMotionFilm:true)
        defer { panel.orderOut(nil); board.releaseGlobally() }
        state.hidePanel = { [weak panel] in panel?.orderOut(nil) }
        let count = board.changeCount
        state.stage = .finishing
        state.original = "I can send it by Friday"
        let final = "I can’t send it by Friday."
        state.finishedSpeech(final,issue:nil,explicitlyStopped:true)
        guard let first = state.preview, first.transcriptWarning != nil,
              first.after == final, state.destination == nil else {
            throw PadCheck.Failure("Missing compact comparison")
        }
        panel.setContentSize(NSSize(width:InkPreview.width,height:first.height))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        let film = try ViewRecorder(window:panel,root:root,name:"compare",
            label:"Scripted transcripts  /  no microphone",scene:"check-negative")
        film.start()
        defer { film.cancel() }
        try await PadCheck.wait(1.8)
        guard panel.isKeyWindow, state.canUse else { throw PadCheck.Failure("Comparison not visible") }
        state.comparePreview(first)
        film.scene = "see-live"
        try await PadCheck.wait(1.75)
        guard let live = state.preview, live.showingLive, !state.canUse,
              panel.handleCopyKey(try PadCheck.key(panel,at:film.now)),
              panel.handleCopyKey(try PadCheck.key(panel,at:film.now,up:true)),
              board.changeCount == count else { throw PadCheck.Failure("The live text could leave review") }
        state.comparePreview(live)
        film.scene = "see-final"
        try await PadCheck.wait(1.65)
        guard state.canUse, state.preview?.showingLive == false, state.proposal == final,
              panel.handleCopyKey(try PadCheck.key(panel,at:film.now)), state.returnHeld,
              board.changeCount == count else { throw PadCheck.Failure("Unexpected transfer on key down") }
        film.scene = "confirm-copy"
        try await PadCheck.wait(0.38)
        try film.finish()
        guard panel.handleCopyKey(try PadCheck.key(panel,at:film.now,up:true)),
              board.string(forType:.string) == final, !panel.isVisible else {
            throw PadCheck.Failure("Command Return did not copy the displayed final and hide")
        }
        print("PASS  Compact film compared a negative and copied only the final on a fresh key release")
    }

    private static func setup(_ model:BarState, _ root:URL) async throws {
        let wizard = FirstRun(state:model)
        wizard.precision = SpeechModel.shared.precision
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:596,height:504),
                              styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView:SetupView(wizard:wizard) { _ in })
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await PadCheck.wait(0.35)
        let film = try ViewRecorder(window:window,root:root,name:"setup",label:"Setup walkthrough",scene:"setup")
        film.start()
        defer { film.cancel() }
        try await PadCheck.wait(2.5)
        wizard.page = 1
        film.scene = "practice"
        try await PadCheck.wait(2.1)
        wizard.page = 2
        film.scene = "finish"
        try await PadCheck.wait(3.1)
        try film.finish()
    }

    private static func styles(_ pad:ProsePad, _ root:URL) async throws {
        guard let window = pad.window else { throw PadCheck.Failure("No editor") }
        let film = try ViewRecorder(window:window,root:root,name:"styles",
                                    label:"Local edits in Prose Pad",scene:"original")
        film.start()
        defer { film.cancel() }
        try await PadCheck.styles(pad,scene:{ film.scene = $0 })
        try film.finish()
    }

    private static func compareSpeech(_ pad:ProsePad, _ film:ViewRecorder, _ words:String) async throws {
        // Feed the actual returned text into the editor. Do not retype, tidy
        // punctuation or copy the normalized scoring reference into the Pad.
        for channel in [Channel.messages,.email] {
            pad.select(channel)
            pad.review()
            guard let item = pad.preview,
                  item.before.utf8.elementsEqual(words.utf8), pad.field.string.utf8.elementsEqual(words.utf8),
                  item.after.contains("revised drawings by noon on Tuesday"),
                  item.after == (channel == .messages ? "i'll send the revised drawings by noon on Tuesday" :
                                "I will send the revised drawings by noon on Tuesday.") else {
                print("Pace preview",channel.label,pad.preview?.after.debugDescription ?? pad.notice)
                throw PadCheck.Failure("Spoken style or deadline changed")
            }
            film.scene = channel == .messages ? "messages" : "email"
            try await PadCheck.wait(1.5)
            guard pad.visibleEdit && pad.field.string.utf8.elementsEqual(words.utf8)
            else { throw PadCheck.Failure("Unapproved change while reading the spoken suggestion") }
            pad.apply(item)
            guard pad.field.string.utf8.elementsEqual(item.after.utf8) else { throw PadCheck.Failure("Apply failed") }
            film.scene = channel == .messages ? "applied" : "deadline"
            try await PadCheck.wait(1.0)
            if channel == .email {
                guard let window = pad.window, let command = NSEvent.keyEvent(
                    with:.keyDown,location:.zero,modifierFlags:.command,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,characters:"z",charactersIgnoringModifiers:"z",isARepeat:false,keyCode:6)
                else { throw PadCheck.Failure("Missing local Undo event") }
                NSApp.sendEvent(command)
            } else {
                pad.undo()
            }
            guard pad.field.string.utf8.elementsEqual(words.utf8) else {
                print("Spoken Undo mismatch",channel.label,"wanted",words.utf8.count,
                      "received",pad.field.string.utf8.count,"still edited",pad.field.string == item.after,
                      "can undo",pad.field.undoManager?.canUndo == true,"live",pad.live,
                      "key",pad.window?.isKeyWindow == true)
                throw PadCheck.Failure("Lost recognition bytes")
            }
            film.scene = channel == .messages ? "restored" : "recovered"
            try await PadCheck.wait(1.05)
            print("PASS  Spoken style",channel.label,"held deadline and restored every byte")
        }
    }

    private static func speak(_ pad:ProsePad, _ model:BarState, _ root:URL, _ board:NSPasteboard,
                              reading:Bool = false, fast:Bool = false, long:Bool = false) async throws {
        let extended = long ? try PassageCheck.filmInput(root.deletingLastPathComponent()) : nil
        let phrase = extended?.text ?? (fast ? ProsePad.example :
            (reading ? "Oh no, I'm quite sure he didn't." : "I might be free on Friday after six"))
        let packets:[AVAudioPCMBuffer]
        if let extended {
            guard reading, !fast else { throw PadCheck.Failure("Invalid film configuration") }
            packets = extended.packets
        } else if reading || fast {
            let file = root.deletingLastPathComponent().appendingPathComponent(
                fast ? "Prose-pace.wav" : "LibriSpeech-1272-135031-0018.wav")
            packets = try SpeedCheck.reading(at:file,reference:phrase)
            guard packets.reduce(0,{ $0+Int($1.frameLength) }) == (fast ? 73561 : 39119)
            else { throw PadCheck.Failure("Incomplete recording") }
        } else { packets = try await SpeedCheck.packets(for:phrase,rate:0.48) }
        try await SpeechModel.shared.prepare()
        guard let window = pad.window else { throw PadCheck.Failure("No Pad destination") }
        model.verbatim = true
        model.streaming = true
        model.capture = { ProsePad.capture() }
        pad.select(.messages)
        try await PadCheck.ready(pad)
        let label = long ? "18.29 s  /  human speech" : (fast ? "235 wpm  /  synthetic speech" :
            (reading ? "LibriSpeech  /  local Parakeet" : "Synthesized voice  /  local Parakeet"))
        let name = long ? "passage" : (fast ? "pace" : (reading ? "reading" : "speech"))
        var captured = ""
        let film = try ViewRecorder(window:window,root:root,name:name,
                                    label:label,scene:"idle")
        model.resized = { [weak model,weak pad] in
            guard let model else { return }
            pad?.layoutLive(model)
        }
        defer { film.cancel(); model.reset(); model.resized = nil }
        film.start()
        try await PadCheck.wait(0.85)
        for move in ((reading || fast) ? [false] : [false,true]) {
            model.reset()
            let initial = move ? "Friday or Tuesday?" : ""
            if move {
                pad.field.insertText(initial,replacementRange:NSRange(location:0,length:0))
                pad.field.setSelectedRange(NSRange(location:initial.utf16.count,length:0))
                try await PadCheck.wait(0.55)
            }
            board.clearContents()
            guard board.setString("UNTOUCHED",forType:.string) else { throw PadCheck.Failure("No test pasteboard") }
            film.scene = "listening"
            var feeder:Task<Void,Never>?
            defer { feeder?.cancel() }
            var watchedInline = false
            var wrapped = false, premature = false
            var heard = Set<String>()
            model.begin(fixture:{ sink in
                feeder = Task { @MainActor in
                    if reading || fast { film.startReading() }
                    let start = ProcessInfo.processInfo.systemUptime
                    var seconds = 0.0
                    for (i,pcm) in packets.enumerated() {
                        seconds += Double(pcm.frameLength)/pcm.format.sampleRate
                        let wait = start + seconds - ProcessInfo.processInfo.systemUptime
                        if wait > 0 {
                            do { try await PadCheck.wait(wait) } catch { return }
                        }
                        if Task.isCancelled { return }
                        StreamingSpeech.enqueue(pcm,sink)
                        if let line = pad.liveLine, !line.text.isEmpty, model.stage == .listening {
                            watchedInline = true
                            if (fast || long), let ink = pad.liveInk {
                                heard.insert(ink.source)
                                if !ink.rows.isEmpty { wrapped = true; film.scene = "wrapped" }
                                if ink.source != model.original || pad.field.string != initial ||
                                    !ink.source.hasSuffix(ink.rows.joined() + line.text) ||
                                    (ink.hiddenRows == 0 && ink.rows.joined() + line.text != model.original) { premature = true }
                            }
                        }
                        if move && i == packets.count*2/3 {
                            pad.field.setSelectedRange(NSRange(location:0,length:6))
                            film.scene = "moved"
                        }
                    }
                    if !move { film.scene = "stopping" }
                    if reading || fast { film.stopReading() }
                    model.finish()
                }
            })
            guard model.destination != nil else { throw PadCheck.Failure("Pad not bound") }
            for _ in 0..<(long ? 1500 : 480) {
                if !model.recording { break }
                try await PadCheck.wait(0.02)
            }
            let words = model.original
            if reading || fast {
                guard let timing = model.resultTime,
                      model.copiedAndHidden ? timing.insertionMs != nil : timing.insertionMs == nil
                else {
                    print("Recording diagnostics",name,"stage",model.stage,"elapsed",model.elapsed,
                          "final",model.fixtureTiming?.samples ?? -1,"ready",model.resultTime?.readyMs ?? -1,
                          "insert",model.resultTime?.insertionMs ?? -1,"hidden",model.copiedAndHidden,
                          "message",model.message)
                    throw PadCheck.Failure("Missing result or insertion timing")
                }
                film.latency = timing
                film.decoder = model.fixtureTiming
                if long {
                    if let t = film.decoder {
                        print("Passage clock",t.samples,"ms to final",timing.finalMs,
                              "setup",Int(t.setupMs),"decode",Int(t.decodeMs),
                              "hits",t.reusedWindows,"misses",t.uncachedWindows)
                    }
                    guard let phase = film.decoder, phase.samples == 292640,
                          phase.reusedWindows >= 1, phase.uncachedWindows >= 1,
                          DictationMetrics.words(words)?.last == DictationMetrics.words(phrase)?.last
                    else { throw PadCheck.Failure("Lost the ending, the audio or the cached portion of the filmed take") }
                    print("PASS  Filmed take preserves ending, hits",phase.reusedWindows,"misses",phase.uncachedWindows)
                }
                print("Measured",name,"final ms",timing.finalMs,
                      "ready ms",timing.readyMs,"auto insert ms",timing.insertionMs ?? -1)
            }
            print(fast ? "Fast demo" : (reading ? "Reading demo" : "Synthetic demo"),
                  "move",move,"partial visible",watchedInline,"final",words.debugDescription,model.message)
            if (fast || long) && !model.copiedAndHidden {
                // The live and final decoders can disagree. Exercise explicit
                // approval, but only after checking the real final and target.
                guard model.stage == .review, model.canUse, model.message.contains("Check"),
                      model.proposal == words, model.destination != nil, pad.field.string == initial,
                      board.string(forType:.string) == "UNTOUCHED",
                      (long ? !words.isEmpty : DictationMetrics.wordErrorRate(reference:phrase,transcript:words) == 0)
                else { throw PadCheck.Failure("Unexpected review state or wrong final transcript") }
                // Wait for AppKit to paint the real held transcript, not
                // merely for the recognizer callback or a timer to fire.
                guard let held = pad.transcript, held.after.utf8.elementsEqual(words.utf8),
                      !pad.comparingLive, !pad.targetLost else {
                    throw PadCheck.Failure("The final transcript was not in the Pad")
                }
                for _ in 0..<60 {
                    if pad.visibleEdit { break }
                    try await PadCheck.wait(0.01)
                }
                guard pad.visibleEdit else { throw PadCheck.Failure("The transcript was never drawn") }
                func key(_ t:TimeInterval, repeatKey:Bool = false) throws -> NSEvent {
                    guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                        timestamp:t,windowNumber:window.windowNumber,context:nil,
                        characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:repeatKey,keyCode:36)
                    else { throw PadCheck.Failure("Missing confirmation event") }
                    return event
                }
                NSApp.sendEvent(try key(0.01))
                NSApp.sendEvent(try key(ProcessInfo.processInfo.systemUptime,repeatKey:true))
                guard pad.field.string == initial, !model.copiedAndHidden, board.string(forType:.string) == "UNTOUCHED"
                else { throw PadCheck.Failure("Queued or repeated Return approved a transcript") }
                film.scene = "checked"
                try await PadCheck.wait(1.1)
                if fast, !held.before.isEmpty, held.before != held.after {
                    // Compare the real last partial with the actual result.
                    // A key received on the provisional view cannot commit.
                    pad.compareTranscript(held,presentation:pad.presentation)
                    film.scene = "compare-live"
                    try await PadCheck.wait(1.5)
                    NSApp.sendEvent(try key(ProcessInfo.processInfo.systemUptime))
                    guard pad.comparingLive, !model.copiedAndHidden, pad.field.string == initial,
                          board.string(forType:.string) == "UNTOUCHED" else {
                        throw PadCheck.Failure("The comparison reached a destination")
                    }
                    let early = try key(ProcessInfo.processInfo.systemUptime)
                    pad.compareTranscript(held,presentation:pad.presentation)
                    film.scene = "compare-final"
                    try await PadCheck.wait(1.2)
                    NSApp.sendEvent(early)
                    guard !pad.comparingLive, !pad.targetLost, !model.copiedAndHidden else {
                        throw PadCheck.Failure("An earlier key confirmed the returned transcript")
                    }
                    print("PASS  Live comparison was read-only. Returning required a fresh approval")
                }
                guard model.canUse, model.proposal == words, pad.field.string == initial, pad.visibleEdit,
                      pad.transcript?.version == held.version else {
                    throw PadCheck.Failure("Draft or target changed while checking the result")
                }
                NSApp.sendEvent(try key(ProcessInfo.processInfo.systemUptime))
                guard pad.transcript == nil else { throw PadCheck.Failure("Review did not clear") }
                print("PASS ",name,"painted the final in Pad, ignored queued and repeated Return, then accepted ⌘Return")
            }
            guard model.copiedAndHidden, long ? !words.isEmpty :
                DictationMetrics.wordErrorRate(reference:phrase,transcript:words) == 0 else {
                throw PadCheck.Failure("Speech demo did not finish with the required result")
            }
            if long {
                guard wrapped, !premature, heard.count >= 4, pad.liveInk == nil else {
                    throw PadCheck.Failure("Lost the live reading or wrote before Stop")
                }
                captured = words
            }
            if !move {
                guard watchedInline, pad.field.string == words,
                      board.string(forType:.string) == "UNTOUCHED" else { throw PadCheck.Failure("Unverified inline insertion") }
                film.scene = "inserted"
                try await PadCheck.wait(long ? 4.0 : (reading ? 2.65 : 1.4))
                if fast {
                    guard heard.count >= 3, wrapped, !premature, pad.liveInk == nil else {
                        throw PadCheck.Failure("Lost or duplicated the live multi-line transcript")
                    }
                    print("PASS  Fast PCM wrapped live",heard.count,"different partials. No premature write")
                    try await compareSpeech(pad,film,words)
                    pad.undo()
                    guard pad.field.string.isEmpty else { throw PadCheck.Failure("Dictation not a separate undo unit") }
                    print("PASS  Second Undo removed just the spoken take")
                    film.scene = "undo"
                    try await PadCheck.wait(0.75)
                    continue
                }
                pad.undo()
                guard pad.field.string.isEmpty else { throw PadCheck.Failure("Dictation Undo failed") }
                film.scene = "undo"
                try await PadCheck.wait(0.98)
            } else {
                guard pad.field.string == initial, board.string(forType:.string) == words,
                      pad.field.selectedRange() == NSRange(location:0,length:6) else {
                    throw PadCheck.Failure("Selection control was overwritten")
                }
                film.scene = "refused"
                try await PadCheck.wait(1.75)
            }
        }
        try film.finish()
        if long {
            let errors = try await PassageCheck.verifyFilm(captured,packets,phrase)
            print("PASS  Uncut 18.29 s reading, same UTF-8 as full replay. Errors",errors,"of 43")
            let path = root.appendingPathComponent(name).appendingPathComponent("errors.txt")
            try String(errors).write(to:path,atomically:true,encoding:.utf8)
        }
        pad.window?.close()
        model.didShow()
        guard model.stage == .idle, model.original.isEmpty, model.proposal.isEmpty else {
            throw PadCheck.Failure("Dismissed Pad dictation reappeared after close")
        }
        print("PASS  Closed Pad cannot reveal hidden speech through Show Prose")
    }

    static func run() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted",
              let tmp = env["RUNNER_TEMP"], tmp.hasPrefix("/") else { return false }
        let root = URL(fileURLWithPath:tmp,isDirectory:true).appendingPathComponent("native-films",isDirectory:true)
        NSApp.appearance = NSAppearance(named:.aqua)
        NSApp.activate()
        let board = NSPasteboard.withUniqueName()
        let model = BarState(pasteboard:board)
        let pad = ProsePad.shared
        print("Hosted Reduce Motion", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              "Recording the normal-motion variant in Prose Pad and compact review")
        defer { pad.window?.close(); board.releaseGlobally() }
        var okay = true
        do { try await setup(model,root) }
        catch { print("FAIL  Setup recording",error.localizedDescription); okay = false }
        pad.show(state:model,fullMotionFilm:true)
        do {
            try await PadCheck.ready(pad)
            try await styles(pad,root)
        } catch { print("FAIL  Style recording",error.localizedDescription); okay = false }
        pad.window?.close()
        pad.show(state:model,fullMotionFilm:true)
        do {
            try await PadCheck.ready(pad)
            try await speak(pad,model,root,board)
        } catch { print("FAIL  Speech recording",error.localizedDescription); okay = false }
        pad.window?.close()
        pad.show(state:model,fullMotionFilm:true)
        do {
            try await PadCheck.ready(pad)
            try await speak(pad,model,root,board,reading:true)
        } catch { print("FAIL  Reading recording",error.localizedDescription); okay = false }
        pad.window?.close()
        pad.show(state:model,fullMotionFilm:true)
        do {
            try await PadCheck.ready(pad)
            try await speak(pad,model,root,board,fast:true)
        } catch { print("FAIL  Fast recording",error.localizedDescription); okay = false }
        pad.window?.close()
        pad.show(state:model,fullMotionFilm:true)
        do {
            try await PadCheck.ready(pad)
            try await speak(pad,model,root,board,reading:true,long:true)
        } catch { print("FAIL  Long recording",error.localizedDescription); okay = false }
        pad.window?.close()
        do { try await compare(root) }
        catch { print("FAIL  Compact recording",error.localizedDescription); okay = false }
        return okay
    }
}
