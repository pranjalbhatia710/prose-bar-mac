import AppKit

// Available only through --selection-check. Use the shipped application event
// dispatcher, floating review panel and clipboard writer. All key events stay
// inside this process. Never open the user's pasteboard, microphone or drafts.
@MainActor
enum SelectionCheck {
    @MainActor private final class PracticeInput: PracticeSource {
        var ready: ((Double)->Void)?
        var text: ((String)->Void)?
        var ended: ((String,String?)->Void)?
        var stops = 0
        func startPractice(local:Bool, partial:@escaping (String)->Void, level:@escaping (Double)->Void,
                           completion:@escaping (String,String?)->Void) {
            ready = level
            text = partial
            ended = completion
        }
        func finish() { stops += 1 }
        func cancel() { ready = nil; text = nil; ended = nil }
    }

    private static func checkPractice(_ model:BarState) {
        let source = PracticeInput()
        var elapsed:TimeInterval = 0
        var jobs = [(TimeInterval,@MainActor ()->Void)]()
        let wizard = FirstRun(state:model,audio:source) { delay, work in jobs.append((elapsed+delay, work)) }
        func advance(to now:TimeInterval) {
            elapsed = now
            while let item = jobs.first, item.0 <= now {
                jobs.removeFirst()
                item.1()
            }
        }
        wizard.practice()
        advance(to:20)
        check(wizard.awaitingInput && source.stops == 0 && jobs.isEmpty, "permission consumed practice")
        source.ready?(0)
        source.ready?(0.4)
        source.text?("I might be free Friday")
        advance(to:34)
        check(wizard.sample == "I might be free Friday" && jobs.count == 1 && source.stops == 0,
              "insufficient practice time or duplicate deadline")
        advance(to:35)
        check(source.stops == 1 && wizard.finishing, "practice did not stop after 15 seconds")
        source.ended?("I might be free Friday after six.",nil)
        check(!wizard.listening && !wizard.awaitingInput && !wizard.finishing &&
              wizard.sample == "I might be free Friday after six.", "practice lost the final words")
        wizard.practice()
        let late = source.ready
        wizard.practice()
        late?(0.6)
        check(!wizard.listening && !wizard.awaitingInput && jobs.isEmpty && source.stops == 1,
              "cancelled microphone request came back")
        wizard.practice()
        source.ended?("","Permission denied")
        source.ready?(0.2)
        check(!wizard.listening && !wizard.awaitingInput && wizard.note == "Permission denied" &&
              jobs.isEmpty, "permission denial started recording")
        wizard.practice()
        source.ready?(0)
        advance(to:40)
        wizard.cancel()
        wizard.practice()
        source.ready?(0)
        advance(to:50)
        check(wizard.listening && !wizard.finishing && source.stops == 1, "stale timer ended a retry")
        wizard.cancel()
        print("PASS  Practice virtual clock: 20 s permission delay, 15 s recording, denial, cancellation and stale timer")
    }

    static func run() {
        let app = ProseApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        guard app is ProseApplication else { fail("unexpected event dispatcher") }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let model = BarState(pasteboard:clipboard)
        checkPractice(model)
        let view = NSTextView(frame:NSRect(x:0,y:0,width:300,height:70))
        view.string = "RED SUN"
        let editor = NSPanel(contentRect:view.frame, styleMask:[.nonactivatingPanel,.titled],
                             backing:.buffered, defer:false)
        editor.alphaValue = 0
        editor.contentView = view
        editor.isReleasedWhenClosed = false
        editor.makeKeyAndOrderFront(nil)
        check(editor.makeFirstResponder(view) && editor.firstResponder === view, "editor focus")
        defer { editor.orderOut(nil) }
        let red = NSRange(location:0,length:3), sun = NSRange(location:4,length:3)
        let panel = BarPanel(model:model)
        panel.alphaValue = 0
        panel.setContentSize(NSSize(width:465,height:446))
        panel.center()
        defer { panel.orderOut(nil) }
        var hides = 0
        model.hidePanel = {
            hides += 1
            panel.orderOut(nil)
        }
        func show() {
            model.didShow()
            panel.makeKeyAndOrderFront(nil)
            panel.contentView?.layoutSubtreeIfNeeded()
            check(panel.isVisible && panel.isKeyWindow && app.keyWindow === panel && model.panelIsKey,
                  "review did not take key focus")
        }
        func begin(_ initial: NSRange) {
            clipboard.clearContents()
            check(clipboard.setString("UNCHANGED", forType:.string), "private pasteboard")
            view.setSelectedRange(initial)
            model.reset()
            model.stage = .review
            model.channel = .email
            model.update("BLUE")
            model.keep()
            hides = 0
            show()
        }
        func key(_ type: NSEvent.EventType, code: UInt16 = 36, mods: NSEvent.ModifierFlags = .command,
                 repeated: Bool = false) {
            let chars = code == 76 ? "\u{3}" : "\r"
            guard let event = NSEvent.keyEvent(with:type, location:.zero, modifierFlags:mods,
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:panel.windowNumber,
                context:nil, characters:chars, charactersIgnoringModifiers:chars,
                isARepeat:repeated, keyCode:code) else { fail("could not construct event") }
            app.sendEvent(event)
        }
        func untouched(_ reason:String) {
            check(hides == 0 && panel.isVisible && clipboard.string(forType:.string) == "UNCHANGED",reason)
        }
        for start in [red, NSRange(location:0,length:0)] {
            begin(start)
            let before = clipboard.changeCount
            key(.keyDown)
            view.setSelectedRange(sun)
            key(.keyDown,repeated:true)
            key(.keyDown,repeated:true)
            untouched("closed or copied on key down")
            key(.keyUp,mods:[])
            check(hides == 1 && !panel.isVisible && model.copiedAndHidden, "did not hide exactly once")
            check(clipboard.changeCount > before && clipboard.string(forType:.string) == "BLUE", "wrong pasteboard value")
            check(view.string == "RED SUN" && view.selectedRange() == sun,"selection or text changed")
            let after = clipboard.changeCount
            model.copy()
            check(after == clipboard.changeCount && hides == 1,"hidden copy repeated")
            print("PASS  ⌘Return",start,"→",sun,"during held key. RED SUN unchanged, BLUE copied once, panel hidden.")
        }

        begin(red)
        model.update("Meet Friday.")
        model.showResponse("Meet Monday.")
        check(!model.canUse,"control should be blocked")
        key(.keyDown); key(.keyUp)
        untouched("blocked proposal copied")
        model.keep()
        model.reviewAPI()
        let frozen = model.approved
        if CommandLine.arguments.contains("--expect-test-connector") {
            // Run only with the separately owned local fixture. This checks
            // that the actual SwiftUI preview queried /status with no draft.
            let until = Date().addingTimeInterval(4)
            while model.connectorStatus == .checking && Date() < until {
                RunLoop.main.run(until:Date().addingTimeInterval(0.025))
            }
            check(model.connectorStatus == .configured, "preview never showed fixture status")
            print("PASS  Real preview loaded the test connector status before the shortcut.")
        }
        key(.keyDown); key(.keyUp)
        untouched("confirmation got a copy")
        check(model.stage == .confirm && frozen != nil && model.approved == frozen, "shortcut confirmed request")
        model.cancelAPI()
        key(.keyDown)
        model.update("CHANGED")
        key(.keyUp)
        untouched("copied an edit that arrived mid-chord")
        print("PASS  Blocked suggestion, API confirmation and mid-chord edit stayed open with clipboard intact.")

        begin(red)
        key(.keyDown)
        panel.orderOut(nil)
        show()
        key(.keyUp)
        untouched("focus loss left a pending copy")
        key(.keyDown,code:76,mods:[.command,.numericPad])
        key(.keyUp,code:76,mods:[.command,.numericPad])
        check(hides == 1 && clipboard.string(forType:.string) == "BLUE", "keypad Enter")
        show()
        check(model.canUse && model.proposal == "BLUE","reopen lost original")
        key(.keyDown); key(.keyUp)
        check(hides == 2 && !panel.isVisible, "second deliberate copy")
        print("PASS  Hide/reopen canceled pending copy. Keypad Enter and deliberate second copy worked.")

        begin(red)
        key(.keyDown)
        key(.keyDown,code:76,mods:[.command,.numericPad])
        key(.keyUp,code:76,mods:[.command,.numericPad])
        untouched("keypad Enter hid the panel with Return held")
        key(.keyDown,repeated:true)
        key(.keyUp)
        untouched("overlapping keys copied on final release")
        key(.keyDown)
        model.copy()
        untouched("a button click hid the panel with Return held")
        key(.keyUp)
        check(hides == 1 && clipboard.string(forType:.string) == "BLUE", "copy on single release")
        print("PASS  Overlapping Return keys canceled. A button click during a held shortcut waited for release.")

        begin(red)
        key(.keyDown)
        editor.makeKeyAndOrderFront(nil)
        check(app.keyWindow === editor && !model.panelIsKey, "second window focus")
        view.setSelectedRange(sun)
        show()
        key(.keyUp)
        untouched("a pending copy survived a focus change")
        check(view.string == "RED SUN" && view.selectedRange() == sun, "focus switch wrote to the editor")
        print("PASS  Switching to another editor window canceled the held gesture.")

        begin(red)
        model.update("Try again.")
        model.keep()
        key(.keyDown,mods:[.command,.shift])
        key(.keyUp,mods:[.command,.shift])
        untouched("a modified shortcut transferred text")
        model.copy()
        check(hides == 1 && clipboard.string(forType:.string) == model.original, "button copy")
        print("PASS  Extra modifiers did not trigger Copy. Button path copied and hid.")

        begin(red)
        key(.keyDown)
        model.update("GREEN"); model.keep()
        model.update("BLUE"); model.keep()
        key(.keyUp)
        untouched("draft changed and reverted before release")
        panel.orderOut(nil)
        view.allowsUndo = true
        let direct = NativeEditor(view)
        model.capture = { Insertion(direct) }
        func startAtCursor() {
            model.reset()
            editor.makeKeyAndOrderFront(nil)
            view.string = "RED SUN"
            view.setSelectedRange(NSRange(location:4,length:0))
            check(editor.makeFirstResponder(view), "did not focus test editor")
            clipboard.clearContents()
            check(clipboard.setString("UNCHANGED",forType:.string),"board reset")
            hides = 0
            model.begin(typing:true)
            check(model.destination != nil,"real text view did not yield a caret")
            model.channel = .messages
            model.stage = .finishing
            panel.orderFrontRegardless()
        }
        startAtCursor()
        model.finishedSpeech("BLUE",issue:nil,explicitlyStopped:true)
        check(view.string == "RED "+model.proposal+"SUN" && hides == 1 && !panel.isVisible,
              "direct delivery failed")
        check(clipboard.string(forType:.string) == "UNCHANGED","direct insertion touched clipboard")
        check(view.undoManager?.canUndo == true,"direct insert has no Undo")
        view.undoManager?.undo()
        check(view.string == "RED SUN","editor Undo did not restore original")
        // Final validation can decline after the review already said Insert.
        // A reviewed Pad action then needs a separate decision to copy.
        startAtCursor()
        model.stage = .review
        model.update("BLUE")
        model.keep()
        check(model.canUse && model.destination != nil, "reviewed transfer was not armed")
        let clipboardVersion = clipboard.changeCount
        view.setSelectedRange(sun)
        model.deliver(copyIfUnavailable:false)
        check(view.string == "RED SUN" && view.selectedRange() == sun && hides == 0 &&
              model.destination == nil && model.canUse && clipboard.changeCount == clipboardVersion,
              "declined reviewed Insert copied automatically")
        model.copy()
        check(clipboard.string(forType:.string) == "BLUE" && hides == 1, "explicit Copy failed after decline")
        print("PASS  Failed final validation of reviewed Insert requires explicit Copy")
        startAtCursor()
        view.setSelectedRange(sun)
        model.finishedSpeech("BLUE",issue:nil,explicitlyStopped:true)
        check(view.string == "RED SUN" && view.selectedRange() == sun && hides == 1 &&
              clipboard.string(forType:.string) == model.proposal,"selection did not fall back")
        startAtCursor()
        view.setSelectedRange(red)
        view.setSelectedRange(NSRange(location:4,length:0))
        model.finishedSpeech("BLUE",issue:nil,explicitlyStopped:true)
        check(view.string == "RED SUN" && hides == 1 && clipboard.string(forType:.string) == model.proposal,
              "restored selection did not invalidate capture")
        startAtCursor()
        model.finishedSpeech("BLUE",issue:"Interrupted",explicitlyStopped:true)
        untouched("partial speech transferred"); check(view.string == "RED SUN","partial result wrote")
        startAtCursor()
        for (final, failed) in [("",false),("  ",false),("I can attend",true)] {
            let issue = SpeechInput.finalIssue(text:final,failed:failed)
            check(issue != nil, "uncertain final recognized as clean")
            model.finishedSpeech("I can attend",issue:issue,explicitlyStopped:true)
            check(hides == 0 && model.stage == .review && model.original == "I can attend" &&
                  view.string == "RED SUN" && clipboard.string(forType:.string) == "UNCHANGED","stale partial transferred")
            startAtCursor()
        }
        check(SpeechInput.finalIssue(text:"I can't attend",failed:false)==nil,"clean final failed")
        print("PASS  Blank and failed speech finals held the partial in review. Nonempty clean final accepted.")
        if #available(macOS 26.0, *) {
            var speech = ModernSpeech.Transcript()
            speech.receive("Meet Friday", isFinal:true)
            speech.receive(" after", isFinal:false)
            speech.receive(" after six", isFinal:false)
            speech.receive("", isFinal:false)
            speech.receive("  ", isFinal:true)
            let partial = speech.outcome(issue:nil)
            check(partial.text == "Meet Friday after six" && partial.issue != nil,
                  "blank result discarded or approved a pending ending")
            model.finishedSpeech(partial.text, issue:partial.issue, explicitlyStopped:true)
            check(model.original == partial.text && model.stage == .review && hides == 0 &&
                  view.string == "RED SUN" && clipboard.string(forType:.string) == "UNCHANGED",
                  "incomplete SpeechAnalyzer ending escaped review")
            speech.receive(" after seven.", isFinal:true)
            let clean = speech.outcome(issue:nil)
            check(clean.text == "Meet Friday after seven." && clean.issue == nil,
                  "final correction duplicated the provisional ending")
            let interrupted = speech.outcome(issue:"Interrupted")
            check(interrupted.text == clean.text && interrupted.issue == "Interrupted",
                  "interruption dropped or approved the latest words")
            startAtCursor()
        }
        model.channel = .email
        let spoken = "I am writing to ask if you could please send the report by Friday."
        model.verbatim = true
        model.finishedSpeech(spoken,issue:nil,explicitlyStopped:true)
        check(view.string == "RED "+spoken+"SUN" && model.preview == nil && hides == 1 &&
              clipboard.string(forType:.string) == "UNCHANGED", "verbatim path rewrote or delayed final words")
        for stop in [true, false] {
            startAtCursor()
            model.channel = .email
            model.finishedSpeech(spoken,issue:stop ? "Interrupted" : nil,explicitlyStopped:stop)
            check(view.string == "RED SUN" && hides == 0 && model.stage == .review &&
                  model.proposal.utf8.elementsEqual(spoken.utf8) && !model.message.isEmpty &&
                  clipboard.string(forType:.string) == "UNCHANGED",
                  "interrupted or timed-out verbatim draft changed or delivered")
            let corrected = String(spoken.dropLast()) + "!"
            model.update(corrected)
            check(model.proposal.utf8.elementsEqual(corrected.utf8) &&
                  model.original.utf8.elementsEqual(corrected.utf8) && model.stage == .review &&
                  view.string == "RED SUN" && hides == 0 && clipboard.string(forType:.string) == "UNCHANGED",
                  "correcting one character in verbatim mode enabled rewriting")
        }
        print("PASS  Verbatim interruptions, timeouts and one-character corrections preserve every byte")
        let conditional = "I will send the revised drawings by noon on Tuesday if you approve."
        let unconditional = "I will send the revised drawings by noon on Tuesday."
        let disagreements = [(conditional,unconditional),
                              ("We can ship if Jo signs today","We can ship today."),
                              ("Start unless I call","Start if I call."),
                              ("I will send it to Jo","I'll send it."),
                              ("I can’t commit Friday","I can commit Friday."),
                              ("I can commit Friday","I can't commit Friday."),
                              ("I can","I cannot attend"),
                              ("I might attend","I will attend."),
                              ("Due by noon on Tuesday","Due by noon on Thursday."),
                              ("Call at six","Call at seven."),
                              ("Call Alex, not Sam","Do not call Alex. Call Sam."),
                              ("Invite Jo, not Sam","Invite Jo, not Alex."),
                              ("Pay five hundred dollars","Pay five thousand dollars."),
                              ("Pay five thousand dollars","Pay five hundred dollars."),
                              ("It costs thirty dollars","It costs fifty dollars."),
                              ("I will not sign","I will sign.")]
        for (early,final) in disagreements {
            for asSpoken in [true,false] {
                startAtCursor()
                view.undoManager?.removeAllActions()
                model.verbatim = asSpoken
                model.useAPIForSpeech = !asSpoken
                model.original = early
                model.finishedSpeech(final,issue:nil,explicitlyStopped:true)
                check(model.proposal == final && model.stage == .review && model.canUse &&
                      model.message.contains("Check") && model.preview == nil && model.approved == nil &&
                      view.undoManager?.canUndo == false &&
                      view.string == "RED SUN" && hides == 0 && clipboard.string(forType:.string) == "UNCHANGED",
                      "speech disagreement escaped review: \(early) -> \(final)")
            }
        }
        model.useAPIForSpeech = false
        model.verbatim = true
        let completions = [(unconditional,conditional),("start if you","Start if you agree."),
                              ("i can commit friday","I can commit Friday."),
                              ("I'll come at six","I will come at 6."),
                              ("Pay five hundred dollars","Pay 500 dollars."),
                              ("I can't drive","I cannot drive."),
                              ("i might be free","I might be free Friday after six."),
                              ("I can't","I cannot attend.")]
        for (early,final) in completions {
            startAtCursor()
            model.original = early
            model.finishedSpeech(final,issue:nil,explicitlyStopped:true)
            check(view.string == "RED "+final+"SUN" && hides == 1 &&
                  clipboard.string(forType:.string) == "UNCHANGED","benign completion delayed or altered")
        }
        print("PASS ",disagreements.count*2,"meaning changes held before insertion or network use,",
              completions.count,"benign completions went straight through")
        model.verbatim = false
        startAtCursor()
        model.channel = .email
        model.finishedSpeech(spoken,issue:nil,explicitlyStopped:true)
        guard let suggestion = model.preview else { fail("local edit skipped approval") }
        check(model.original == spoken && model.proposal != spoken && view.string == "RED SUN" &&
              clipboard.string(forType:.string) == "UNCHANGED" && hides == 0, "local edit transferred")
        model.previewRevealed(suggestion)
        model.openReview(suggestion,keepWords:true)
        model.acceptPreview(suggestion)
        check(model.preview == nil && model.proposal == spoken && view.string == "RED SUN" &&
              hides == 0 && clipboard.string(forType:.string) == "UNCHANGED", "stale approval delivered")
        let longText = String(repeating:"Long paragraph.\n", count:400) + "Friday"
        let longPreview = InkPreview(version:0,before:longText,after:longText+"!",anchor:nil)
        check(longPreview.after.hasSuffix("Friday!") && longPreview.lines == 7,
              "long preview clipped the actual text")
        startAtCursor()
        model.reviewFirst = true
        model.finishedSpeech("Blue lantern",issue:nil,explicitlyStopped:true)
        check(model.destination != nil && hides == 0,"review should hold a live target")
        show()
        check(model.destination == nil && model.panelIsKey,"stale Insert after Pad lost focus")
        check(view.string == "RED SUN" && clipboard.string(forType:.string) == "UNCHANGED","focus copied")
        key(.keyDown)
        key(.keyUp)
        check(hides == 1 && view.string == "RED SUN" && clipboard.string(forType:.string) == model.proposal,
              "explicit Copy after review focus")
        print("PASS  Focusing review invalidated the Pad target before Command Return. Copy required a deliberate gesture.")
        print("PASS  Native automatic insertion, editor Undo, selection fallback, selection restoration, draft restoration and partial speech.")
    }
    static func check(_ condition:Bool, _ message:String) {
        if !condition { fail(message) }
    }
    static func fail(_ message:String) -> Never {
        print("FAIL  Mac selection check —",message)
        exit(1)
    }
}
