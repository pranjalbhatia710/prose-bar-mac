import AppKit

@MainActor enum PadCheck {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ note:String) { errorDescription = note }
    }
    static func wait(_ seconds:Double) async throws {
        try await Task.sleep(for:.seconds(seconds),tolerance:.milliseconds(1))
    }

    static func key(_ window:NSWindow, at time:TimeInterval,
                            repeatKey:Bool = false, up:Bool = false) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with:up ? .keyUp : .keyDown,location:.zero,modifierFlags:.command,
            timestamp:time,windowNumber:window.windowNumber,context:nil,characters:"\r",
            charactersIgnoringModifiers:"\r",isARepeat:repeatKey,keyCode:36)
        else { throw Failure("No local command event") }
        return event
    }

    static func ready(_ pad:ProsePad) async throws {
        for tick in 0..<80 {
            if tick == 3 || tick == 35 {
                // A shell-launched UIElement may still be activating when
                // makeKeyAndOrderFront returns, especially on a hosted desktop.
                NSApp.activate()
                pad.window?.makeKeyAndOrderFront(nil)
                pad.window?.contentView?.layoutSubtreeIfNeeded()
            }
            if pad.window?.isKeyWindow == true, pad.field.window === pad.window {
                pad.window?.makeFirstResponder(pad.field)
                guard pad.editor?.snapshot() != nil else { throw Failure("Pad has no editable native field") }
                return
            }
            try await wait(0.05)
        }
        print("Pad activation",NSApp.isActive,"visible",pad.window?.isVisible == true,
              "key",pad.window?.isKeyWindow == true,"attached",pad.field.window === pad.window,
              "can be key",pad.window?.canBecomeKey == true,"activation",NSApp.activationPolicy().rawValue,
              "front",NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
        throw Failure("Pad did not become key")
    }

    static func styles(_ pad:ProsePad, scene:((String)->Void)? = nil) async throws {
        let sample = ProsePad.example
        let source = "i just wanted to let you know that i will send the revised drawings by noon on Tuesday"
        guard sample.utf8.elementsEqual(source.utf8) else { throw Failure("Cross-platform sample drift") }
        guard pad.field.string.isEmpty else { throw Failure("The scratchpad was not empty") }
        pad.select(.messages)
        pad.sample()
        guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Example did not populate") }
        scene?("original")
        try await wait(scene == nil ? 0.12 : 1.55)
        var variants = Set<String>()
        for channel in [Channel.messages,.email] {
            pad.select(channel)
            try await wait(scene == nil ? 0.07 : 0.52)
            let requested = ProcessInfo.processInfo.systemUptime
            pad.review()
            guard let item = pad.preview else { throw Failure(channel.label+" review missing. "+pad.notice) }
            let expected = channel == .messages
                ? "i'll send the revised drawings by noon on Tuesday"
                : "I will send the revised drawings by noon on Tuesday."
            guard item.after.utf8.elementsEqual(expected.utf8) else {
                throw Failure("Incomplete or duplicated sentence in "+channel.label)
            }
            scene?(channel == .messages ? "messages" : "email")
            pad.apply(item)
            guard pad.field.string == sample && pad.preview != nil else { throw Failure("Applied an unseen suggestion") }
            guard let window = pad.window else { throw Failure("Lost Pad during review") }
            let queued = try key(window,at:ProcessInfo.processInfo.systemUptime)
            for _ in 0..<200 {
                if pad.visibleEdit { break }
                try await wait(0.01)
            }
            let approvalMs = Int(1000*(ProcessInfo.processInfo.systemUptime-requested))
            print("First painted suggestion",channel.label,"ready ms",approvalMs,
                  "independent animation ms",Int(item.sweepSeconds*1000))
            guard pad.visibleEdit, item.after.contains("by noon on Tuesday"),
                  item.after.contains("revised drawings"), item.before == sample,
                  pad.field.string == sample else { throw Failure("Review lost a fact or modified the field") }
            if scene == nil {
                guard window.isKeyWindow else { throw Failure("Lost Pad keyboard focus") }
                // An application-local event. No system event tap or global keystrokes.
                NSApp.sendEvent(queued)
                NSApp.sendEvent(try key(window,at:ProcessInfo.processInfo.systemUptime,repeatKey:true))
                guard pad.preview?.version == item.version, pad.field.string == sample else {
                    throw Failure("Queued or held review key approved the suggestion")
                }
            }
            variants.insert(item.after)
            if scene != nil {
                try await wait(1.48)
                pad.apply(item)
            } else {
                NSApp.sendEvent(try key(window,at:ProcessInfo.processInfo.systemUptime))
            }
            guard pad.field.string.utf8.elementsEqual(item.after.utf8), pad.preview == nil,
                  pad.field.undoManager?.canUndo == true else { throw Failure("Apply did not write once. "+pad.notice) }
            scene?(channel == .messages ? "applied" : "deadline")
            try await wait(scene == nil ? 0.08 : 1.22)
            pad.undo()
            guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Undo did not restore original bytes") }
            pad.apply(item)
            guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Stale approval replayed") }
            scene?(channel == .messages ? "restored" : "recovered")
            print("PASS  Native Pad",channel.label,"→",item.after,"deadline held, exact undo, stale Apply declined")
            try await wait(scene == nil ? 0.08 : 1.18)
        }
        guard variants.count == 2 else { throw Failure("The two styles produced the same result") }
    }

    private static func floatingReview(_ board:NSPasteboard) async throws {
        let model = BarState(pasteboard:board)
        model.channel = .email
        model.stage = .finishing
        let revision = board.changeCount
        model.finishedSpeech(ProsePad.example,issue:nil,explicitlyStopped:true)
        guard let item = model.preview, !model.canUse, model.prepareCopy() == nil else {
            throw Failure("Expected a hidden local edit before showing the panel")
        }
        let panel = BarPanel(model:model)
        panel.setContentSize(NSSize(width:InkPreview.width,height:item.height))
        panel.center()
        defer { panel.orderOut(nil) }
        let began = ProcessInfo.processInfo.systemUptime
        let queued = try key(panel,at:began)
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<200 {
            if model.canUse { break }
            try await wait(0.01)
        }
        guard model.canUse, model.preview?.version == item.version,
              board.changeCount == revision, item.after.contains("noon on Tuesday") else {
            throw Failure("Floating review was inaccessible or transferred without approval")
        }
        print("PASS  Floating suggestion usable after draw ms",Int(1000*(ProcessInfo.processInfo.systemUptime-began)),
              "independent animation ms",Int(item.sweepSeconds*1000))
        guard panel.isKeyWindow, panel.handleCopyKey(queued),
              panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime,up:true)),
              board.changeCount == revision, model.canUse else {
            throw Failure("Queued key approved a newly visible floating suggestion")
        }
        guard panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime)),
              board.changeCount == revision,
              panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime,up:true)),
              board.string(forType:.string) == item.after, model.copiedAndHidden else {
            throw Failure("New approval gesture did not transfer on release")
        }
        print("PASS  Queued and repeated keys rejected, fresh approval succeeds in Pad and panel")

        // Exercise the same review when no host has supplied an insertion
        // range. The only valid destination here is this private pasteboard.
        let revisionAfterEdit = board.changeCount
        model.reset()
        model.stage = .finishing
        model.original = "I can send it by Friday"
        let final = "I can’t send it by Friday."
        model.finishedSpeech(final,issue:nil,explicitlyStopped:true)
        guard let first = model.preview, first.transcriptWarning != nil,
              !first.showingLive, first.after == final else {
            throw Failure("No compact review for the changed negative")
        }
        panel.setContentSize(NSSize(width:InkPreview.width,height:first.height))
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<100 {
            if model.canUse { break }
            try await wait(0.01)
        }
        guard model.canUse, let stale = model.prepareCopy() else { throw Failure("Hidden final transcript") }
        model.comparePreview(first)
        guard let live = model.preview, live.showingLive, live.before == "I can send it by Friday"
        else { throw Failure("Missing live comparison") }
        try await wait(0.10)
        model.copyPreview(live)
        model.acceptPreview(live)
        model.openReview(live)
        guard !model.canUse, model.prepareCopy() == nil, model.preview?.version == live.version,
              board.changeCount == revisionAfterEdit else { throw Failure("Could use provisional text") }
        let early = ProcessInfo.processInfo.systemUptime
        model.comparePreview(live)
        guard !model.canUse else { throw Failure("Returned to a final that had not painted") }
        for _ in 0..<100 {
            if model.canUse { break }
            try await wait(0.01)
        }
        stale()
        model.acceptPreview(first)
        model.copyPreview(first)
        guard let current = model.preview, !current.showingLive, model.canUse,
              !model.approvalIsCurrent(early), board.changeCount == revisionAfterEdit
        else { throw Failure("An old approval survived a comparison") }
        model.openReview(current)
        guard model.preview == nil, panel.handleCopyKey(try key(panel,at:early)),
              panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime,up:true)),
              board.changeCount == revisionAfterEdit, !model.copiedAndHidden else {
            throw Failure("Key from Compare live leaked into Edit")
        }
        guard panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime)),
              panel.handleCopyKey(try key(panel,at:ProcessInfo.processInfo.systemUptime,up:true)),
              board.string(forType:.string) == final, model.copiedAndHidden
        else { throw Failure("Fresh acceptance did not copy the final") }
        print("PASS  Compact review held a changed negative, blocked stale actions and copied the final once")
    }

    private static func wrap(_ pad:ProsePad) throws {
        guard let ticket = ProsePad.capture(), ticket.emptyField,
              let caret = ticket.validatedCaretRect(), let screen = pad.window?.screen?.visibleFrame
        else { throw Failure("No empty native caret for the wrap control") }
        let sentence = "Ask Zoë and Rene\u{301}e about the revised drawings by noon on Tuesday."
        let height = pad.field.visibleRect.height-10
        var old:PadInk?
        pad.beginListening()
        defer { pad.endListening() }
        for value in [String(sentence.prefix(20)),sentence,String(sentence.prefix(23)),sentence] {
            guard let ink = PadInk(text:value,anchor:caret,screen:screen,empty:true,width:330,
                                   height:height,previous:old),
                  pad.follow(ink), ink.hiddenRows == 0, ink.rows.isEmpty == (value != sentence),
                  (ink.rows.joined()+ink.tail.text).utf8.elementsEqual(value.utf8),
                  pad.field.string.isEmpty, pad.field.undoManager?.canUndo != true
            else { throw Failure("Wrapped or shortened partial disappeared or touched the editor") }
            old = ink
        }
        let many = String(repeating:sentence+" ",count:10) + "Final words."
        guard let clipped = PadInk(text:many,anchor:caret,screen:screen,empty:true,width:330,
                                   height:height,previous:old),
              clipped.hiddenRows > 0, many.hasSuffix(clipped.rows.joined()+clipped.tail.text),
              clipped.source == many, pad.follow(clipped), pad.field.string.isEmpty else {
            throw Failure("Longer dictation hid the most recent words")
        }
        for unsafe in ["hello\nworld","hello\tworld","a مرحبا","abc\u{0000}def"] {
            guard PadInk(text:unsafe,anchor:caret,screen:screen,empty:true,width:330,
                         height:height,previous:nil) == nil else { throw Failure("Unverified row direction or bounds") }
        }
        guard PadInk(text:sentence,anchor:caret,screen:screen,empty:false,width:330,
                     height:height,previous:nil) == nil else { throw Failure("Covered an existing draft") }
        pad.textViewDidChangeSelection(Notification(name:NSTextView.didChangeSelectionNotification,object:pad.field))
        guard pad.liveInk == nil && pad.field.string.isEmpty else { throw Failure("Stale wrapped preview") }
        print("PASS  Same-line, wrapped, shortened and scrolling previews kept the native draft empty")
    }

    // An actual empty NSTextView and an isolated pasteboard. Inject two
    // conflicting recognizer callbacks without asking for a microphone.
    private static func checkTranscript(_ pad:ProsePad,_ model:BarState,_ board:NSPasteboard) async throws {
        guard let window = pad.window else { throw Failure("Missing review window") }
        model.resized = { [weak model,weak pad] in
            if let model { pad?.layoutLive(model) }
        }
        defer { model.reset(); model.resized = nil }
        let live = "I can send it by Friday"
        let final = "I can’t send it by Friday."
        enum Case { case switchedWindow, expired, insert }
        for scenario in [Case.switchedWindow,.expired,.insert] {
            let lost = scenario != .insert
            model.reset()
            try await ready(pad)
            board.clearContents()
            guard board.setString("BEFORE",forType:.string) else { throw Failure("No private clipboard") }
            let regularCapture = model.capture
            if scenario == .expired {
                let deadline = ProcessInfo.processInfo.systemUptime + 1.5
                model.capture = { [weak pad] in
                    guard let editor = pad?.editor else { return nil }
                    return Insertion(editor,expiresBy:deadline)
                }
            }
            model.begin(typing:true)
            model.capture = regularCapture
            guard model.destination?.emptyField == true else { throw Failure("Missing test caret") }
            pad.beginListening()
            model.stage = .finishing
            model.original = live
            let early = try key(window,at:ProcessInfo.processInfo.systemUptime)
            model.finishedSpeech(final,issue:nil,explicitlyStopped:true)
            guard let item = pad.transcript, item.before == live, item.after == final, !pad.visibleEdit
            else { throw Failure("Did not preserve the comparison for review") }
            let originalStamp = pad.presentation
            pad.acceptTranscript(item,presentation:originalStamp)
            for _ in 0..<80 {
                if pad.visibleEdit { break }
                try await wait(0.02)
            }
            guard pad.visibleEdit else { throw Failure("Missing transcript paint") }
            NSApp.sendEvent(early)
            pad.compareTranscript(item,presentation:originalStamp)
            try await wait(0.10)
            NSApp.sendEvent(try key(window,at:ProcessInfo.processInfo.systemUptime))
            guard pad.comparingLive, !model.copiedAndHidden, pad.field.string.isEmpty,
                  board.string(forType:.string) == "BEFORE"
            else { throw Failure("The live comparison was inserted") }
            pad.compareTranscript(item,presentation:pad.presentation)
            pad.reveal(item,presentation:originalStamp)
            guard !pad.visibleEdit else { throw Failure("A delayed paint revealed the wrong presentation") }
            for _ in 0..<80 {
                if pad.visibleEdit { break }
                try await wait(0.02)
            }
            guard pad.visibleEdit, !pad.targetLost else { throw Failure("Comparison lost the original caret") }
            pad.acceptTranscript(item,presentation:originalStamp)
            guard !model.copiedAndHidden, pad.field.string.isEmpty else {
                throw Failure("A stale Insert click survived the comparison")
            }
            if scenario == .expired {
                let insertStamp = pad.presentation
                let untouched = board.changeCount
                try await wait(1.55)
                guard model.destination?.hasCurrentAnchor == false, !pad.targetLost, pad.visibleEdit else {
                    throw Failure("The shortened lease did not expire with Insert visible")
                }
                NSApp.sendEvent(try key(window,at:ProcessInfo.processInfo.systemUptime))
                guard pad.targetLost, pad.presentation != insertStamp else {
                    throw Failure("An expired Insert did not request a new approval")
                }
                for _ in 0..<80 {
                    if pad.visibleEdit { break }
                    try await wait(0.02)
                }
                pad.acceptTranscript(item,presentation:insertStamp)
                guard pad.visibleEdit, !model.copiedAndHidden, pad.field.string.isEmpty,
                      board.changeCount == untouched else { throw Failure("Expired Insert changed the clipboard") }
                print("PASS  Expired Insert leaves the field and clipboard untouched until a new Copy approval")
            }
            if scenario == .switchedWindow {
                let insertStamp = pad.presentation
                let pending = try key(window,at:ProcessInfo.processInfo.systemUptime)
                let untouched = board.changeCount
                let other = NSWindow(contentRect:NSRect(x:30,y:30,width:240,height:100),
                                     styleMask:[.titled],backing:.buffered,defer:false)
                other.isReleasedWhenClosed = false
                defer { other.close() }
                other.makeKeyAndOrderFront(nil)
                for _ in 0..<80 {
                    if other.isKeyWindow { break }
                    try await wait(0.02)
                }
                guard other.isKeyWindow, !window.isKeyWindow, pad.targetLost,
                      pad.presentation != insertStamp else { throw Failure("Insert survived a real window switch") }
                pad.reveal(item,presentation:insertStamp)
                window.makeKeyAndOrderFront(nil)
                for _ in 0..<80 {
                    if window.isKeyWindow && pad.visibleEdit { break }
                    try await wait(0.02)
                }
                guard window.isKeyWindow, pad.visibleEdit else { throw Failure("Copy did not appear after focus returned") }
                NSApp.sendEvent(pending)
                pad.acceptTranscript(item,presentation:insertStamp)
                guard pad.targetLost, pad.visibleEdit, !model.copiedAndHidden, pad.field.string.isEmpty,
                      board.changeCount == untouched, board.string(forType:.string) == "BEFORE"
                else { throw Failure("A queued Insert turned into Copy after changing windows") }
                print("PASS  Real window switch invalidates a queued Insert key and click without touching the clipboard")
            }
            NSApp.sendEvent(try key(window,at:ProcessInfo.processInfo.systemUptime))
            guard pad.transcript == nil, model.copiedAndHidden,
                  pad.field.string == (lost ? "" : final), board.string(forType:.string) == (lost ? final : "BEFORE")
            else { throw Failure("The displayed final reached the wrong destination") }
            pad.acceptTranscript(item,presentation:originalStamp)
            if !lost { pad.undo() }
            guard pad.field.string.isEmpty else { throw Failure("Reviewed speech was not one undo unit") }
        }
        print("PASS  In-place review blocks early approval and live text, copies on focus loss, inserts final once")
    }

    static func run() async -> Bool {
        let board = NSPasteboard.withUniqueName()
        let model = BarState(pasteboard:board)
        let pad = ProsePad.shared
        model.capture = { ProsePad.capture() }
        pad.show(state:model)
        defer { pad.window?.close(); board.releaseGlobally() }
        do {
            try await ready(pad)
            try await wait(0.08)
            try wrap(pad)
            try await checkTranscript(pad,model,board)
            try await styles(pad)
            pad.select(.slack)
            pad.review()
            guard let earlier = pad.preview else { throw Failure("Work chat review missing") }
            pad.select(.email)
            guard let latest = pad.preview, latest.version != earlier.version else { throw Failure("Stale style") }
            try await wait(1)
            pad.apply(earlier)
            guard pad.field.string == ProsePad.example, pad.preview?.version == latest.version else {
                throw Failure("An old style selection was accepted")
            }
            let oldCount = board.changeCount
            model.streaming = true
            model.begin(fixture:{ $0.finish() })
            guard model.stage == .idle, model.destination == nil, !pad.live, board.changeCount == oldCount,
                  pad.preview?.version == latest.version else {
                throw Failure("A shortcut started a take over an open review")
            }
            print("PASS  Open suggestion blocks competing dictation and clipboard fallback")
            pad.keep()
            guard pad.preview == nil && pad.field.string == ProsePad.example else { throw Failure("Keep changed draft") }
            print("PASS  Work chat → email while reviewing, old gesture invalidated, exact original kept")
            try await wait(0.08)
            try await ready(pad)
            pad.field.setSelectedRange(NSRange(location:pad.field.string.utf16.count,length:0))
            model.begin(typing:true)
            model.original = "Sample for this window"
            model.proposal = model.original
            guard model.stage == .review, model.destination != nil else { throw Failure("No local draft session") }
            pad.window?.close()
            model.didShow()
            guard model.stage == .idle, model.original.isEmpty, model.proposal.isEmpty,
                  model.destination == nil, pad.field.string.isEmpty, board.changeCount == oldCount else {
                throw Failure("Closed Pad retained review text")
            }
            model.stage = .review
            model.original = "Separate draft"
            pad.show(state:model)
            try await ready(pad)
            guard pad.field.string.isEmpty, pad.field.undoManager?.canUndo != true else { throw Failure("Pad reopened with a draft") }
            pad.window?.close()
            guard model.stage == .review, model.original == "Separate draft" else { throw Failure("Cleared an unrelated review") }
            print("PASS  Closing Pad clears its review and Undo history, preserves an unrelated review")
            try await floatingReview(board)
            return true
        } catch {
            print("FAIL  Native Pad",error.localizedDescription)
            return false
        }
    }
}
