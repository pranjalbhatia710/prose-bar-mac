import AppKit
import CoreText
import SwiftUI

// Scratch space, deliberately separate from every real correspondent's voice.
// Selecting a style here cannot fetch a Mail or Messages reference.
extension Channel {
    var practiceStyle: [String] {
        switch self {
        case .messages: return ["lowercase","use contractions","no final periods"]
        case .email: return ["sentence case","no contractions","add final periods"]
        case .slack: return ["sentence case","use contractions","add final periods"]
        case .social: return ["keep casing","as written","keep punctuation"]
        }
    }
}

// The empty scratchpad owns every pixel of its writing area. A full partial
// replaces the last partial atomically, with the animated mark only on the
// final row. Other apps and nonempty fields keep their single-line guards.
struct PadInk {
    let rows:[String]
    let tail:InkLine
    let step:CGFloat
    let hiddenRows:Int
    let source:String

    init?(text:String,anchor:NSRect,screen:NSRect,empty:Bool,width:CGFloat,height:CGFloat,previous:PadInk?) {
        guard width.isFinite, height.isFinite, (12...29).contains(anchor.height),
              width > 64, height >= anchor.height + 8 else { return nil }
        let gap = ceil(anchor.height+5)
        let capacity = max(1,Int(floor((min(8192,height)-anchor.height-8)/gap))+1)
        var lines = [String]()
        if empty && !text.isEmpty {
            guard text.utf8.prefix(4097).count <= 4096,
                  text.rangeOfCharacter(from:.controlCharacters) == nil,
                  !text.contains(where:{ $0.isNewline }) else { return nil }
            let font = NSFont.systemFont(ofSize:min(20,max(11,(anchor.height*0.81).rounded())))
            let body = NSAttributedString(string:text,attributes:[.font:font])
            let wrap = CTTypesetterCreateWithAttributedString(body)
            var location = 0
            while location < body.length {
                let count = CTTypesetterSuggestLineBreak(wrap,location,Double(width-40))
                guard count > 0, let range = Range(NSRange(location:location,length:count),in:text)
                else { return nil }
                let portion = String(text[range])
                let run = CTTypesetterCreateLine(wrap,CFRange(location:location,length:count))
                for glyphs in CTLineGetGlyphRuns(run) as NSArray {
                    if CTRunGetStatus(glyphs as! CTRun).contains(.rightToLeft) { return nil }
                }
                guard CTLineGetTypographicBounds(run,nil,nil,nil) <= Double(width) else { return nil }
                lines.append(portion)
                location += count
            }
        } else {
            lines = [text]
        }
        guard let last = lines.popLast() else { return nil }
        let skip = max(0,lines.count+1-capacity)
        let old = previous.flatMap { prior in
            prior.hiddenRows + prior.rows.count == lines.count ? prior.tail : nil
        }
        guard let lastLine = InkLine(text:last,anchor:anchor,visible:screen,empty:empty,
                                     previous:old,availableWidth:width) else { return nil }
        rows = Array(lines.dropFirst(skip))
        tail = lastLine
        step = gap
        hiddenRows = skip
        source = text
    }
}

@MainActor final class ProsePad: NSObject, ObservableObject, NSTextViewDelegate, NSWindowDelegate {
    static let shared = ProsePad()
    static let example = "i just wanted to let you know that i will send the revised drawings by noon on Tuesday"
    private let rules = LocalRules()
    private(set) var window: NSWindow?
    private var boundEditor:NativeEditor?
    var editor:NativeEditor? {
        guard let window, field.window === window else { return nil }
        if boundEditor == nil { boundEditor = NativeEditor(field) }
        return boundEditor
    }
    let field = NSTextView(frame:NSRect(x:0,y:0,width:560,height:150))
    private(set) var scroll = NSScrollView()
    @Published private(set) var style = Channel.messages
    @Published private(set) var preview: InkPreview?
    @Published private(set) var transcript: InkPreview?
    // The dictated content has its own version. Two consecutive views of
    // that same final must never share a first-paint or approval callback.
    @Published private(set) var presentation:UInt64 = 0
    @Published private(set) var comparingLive = false
    @Published private(set) var targetLost = false
    @Published private(set) var notice = ""
    @Published private(set) var empty = true
    @Published private(set) var undoable = false
    @Published private(set) var live = false
    @Published private(set) var liveInk: PadInk?
    var liveLine:InkLine? { liveInk?.tail }
    @Published private(set) var visibleEdit = false
    private var displayedAt:TimeInterval?
    weak var state: BarState?
    private var version: UInt64 = 0
    private var shownAtRevision: UInt64?
    // The single, most recent Apply in this window. Any later edit or
    // close invalidates it, including typing and then erasing a character.
    private var appliedEdit: InkPreview?

    private override init() {
        super.init()
        field.isRichText = false
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.font = .systemFont(ofSize:20)
        field.textColor = .labelColor
        field.drawsBackground = false
        field.textContainerInset = NSSize(width:0,height:7)
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.minSize = NSSize(width:0,height:120)
        field.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.setAccessibilityLabel("Prose Pad draft")
        field.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = field
    }

    func show(state:BarState, fullMotionFilm:Bool = false) {
        self.state = state
        if window == nil {
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:650,height:364),
                               styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],
                               backing:.buffered,defer:false)
            win.title = "Prose Pad"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isReleasedWhenClosed = false
            win.isMovableByWindowBackground = true
            win.minSize = NSSize(width:600,height:342)
            win.delegate = self
            let content = NSHostingView(rootView:PadView(pad:self, model:state)
                .environment(\.fullMotionFilm,fullMotionFilm))
            // Switching from writing to review must not resize the window
            // around the intrinsic width of a different set of buttons.
            content.sizingOptions = []
            win.contentView = content
            win.initialFirstResponder = field
            win.center()
            window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window?.contentView?.layoutSubtreeIfNeeded()
        if preview == nil { window?.makeFirstResponder(field) }
        _ = editor
    }

    func windowWillClose(_ notification:Notification) {
        clearTranscript()
        state?.closePadSession()
        appliedEdit = nil
        clearPreview()
        field.breakUndoCoalescing()
        field.string = ""
        field.undoManager?.removeAllActions()
        notice = ""
        empty = true
        undoable = false
        endListening()
    }

    // Insert and Copy have different side effects. Require a fresh approval
    // after the new action paints, even if the final words are identical.
    private func loseTranscriptTarget() {
        guard transcript != nil, state?.inTransfer != true, !targetLost else { return }
        displayedAt = nil
        visibleEdit = false
        presentation &+= 1
        targetLost = true
    }

    func textDidChange(_ notification:Notification) {
        loseTranscriptTarget()
        appliedEdit = nil
        if transcript == nil { clearPreview() }
        empty = field.string.isEmpty
        notice = ""
        undoable = field.undoManager?.canUndo == true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.undoable = self.field.undoManager?.canUndo == true
        }
    }

    func listen() {
        guard !live, preview == nil, transcript == nil, window?.isKeyWindow == true,
              let state, state.canBegin, window?.makeFirstResponder(field) == true else { return }
        notice = ""
        state.begin()
    }

    func textViewDidChangeSelection(_ notification:Notification) {
        loseTranscriptTarget()
        // Stop displaying provisional text as soon as this caret moves.
        // The original editor ticket independently rejects the actual write.
        if liveInk != nil { liveInk = nil }
    }

    func windowDidResignKey(_ notification:Notification) {
        loseTranscriptTarget()
        if liveInk != nil { liveInk = nil }
    }

    func textView(_ textView:NSTextView, shouldChangeTextIn range:NSRange, replacementString:String?) -> Bool {
        // Leave the original caret intact under the comparison. The checked
        // transfer still has to pass NativeEditor's independent revision test.
        transcript == nil || state?.inTransfer == true
    }

    func windowDidResize(_ notification:Notification) {
        if live, let state { layoutLive(state) }
    }

    static func capture() -> Insertion? {
        if shared.window?.isKeyWindow == true {
            guard shared.preview == nil, shared.transcript == nil, let editor = shared.editor else { return nil }
            return Insertion(editor)
        }
        guard let external = ProseInputController.front else { return nil }
        return Insertion(external)
    }

    func beginListening() {
        guard window?.isKeyWindow == true, preview == nil else { return }
        notice = ""
        live = true
    }
    @discardableResult func layoutLive(_ model:BarState) -> Bool {
        guard state === model else { return false }
        if (live || transcript != nil), let item = model.padTranscript,
           window?.isVisible == true, preview == nil {
            endListening()
            if transcript?.version != item.version {
                clearTranscript()
                presentation &+= 1
                targetLost = model.destination?.hasCurrentAnchor != true || window?.isKeyWindow != true ||
                    window?.firstResponder !== field || !field.string.isEmpty
                transcript = item
            }
            return true
        }
        if transcript != nil { clearTranscript() }
        guard model.recording else { endListening(); return false }
        if live, model.stage == .requesting, window?.isKeyWindow == true { return true }
        guard live, let target = model.destination, target.atEnd,
              let caret = model.markCaret, let visible = window?.screen?.visibleFrame,
              let ink = PadInk(text:model.original,anchor:caret,screen:visible,
                               empty:target.emptyField && field.string.isEmpty,
                               width:field.visibleRect.width,height:field.visibleRect.height-10,previous:liveInk),
              follow(ink) else {
            if liveInk != nil { liveInk = nil }
            return false
        }
        return true
    }

    func endListening() {
        if live { live = false }
        if liveInk != nil { liveInk = nil }
    }

    func didTransfer(_ result:String) {
        clearTranscript()
        guard window?.isKeyWindow == true, preview == nil else { return }
        notice = result
    }

    // The Pad knows the real bounds of its own editor. Render the preview at
    // the actual caret, clipped to those bounds. Never type partial words.
    func follow(_ ink:PadInk) -> Bool {
        guard live, let window, window.isKeyWindow, field.window === window,
              window.firstResponder === field else { return false }
        let line = ink.tail
        guard !line.emptyField || field.string.isEmpty else { return false }
        let rect = field.convert(window.convertFromScreen(line.frame),from:nil)
        guard rect.minX >= field.visibleRect.minX-1, rect.minY >= field.visibleRect.minY-1,
              rect.maxY + ink.step*CGFloat(ink.rows.count) <= field.visibleRect.maxY+1,
              rect.minX + line.glide.end + 28 <= field.visibleRect.maxX else { return false }
        liveInk = ink
        return true
    }

    func offset(for line:InkLine) -> CGPoint {
        guard let window else { return .zero }
        let rect = field.convert(window.convertFromScreen(line.frame),from:nil)
        return CGPoint(x:rect.minX-field.visibleRect.minX,y:rect.minY-field.visibleRect.minY)
    }

    func select(_ channel:Channel) {
        guard style != channel, !live, transcript == nil else { return }
        style = channel
        if preview != nil { review() }
        else { notice = ""; window?.makeFirstResponder(field) }
    }

    func sample() {
        guard transcript == nil else { return }
        guard !live, preview == nil, field.string.isEmpty, window?.isKeyWindow == true else { return }
        window?.makeFirstResponder(field)
        field.insertText(Self.example,replacementRange:NSRange(location:0,length:0))
        field.breakUndoCoalescing()
    }

    func review() {
        guard transcript == nil else { return }
        guard !live, window?.isKeyWindow == true, !field.hasMarkedText(), !field.string.isEmpty else { return }
        let original = field.string
        guard original.utf16.count <= 3000 else { notice = "Review up to 3,000 characters at a time."; return }
        field.breakUndoCoalescing()
        let (after,warning) = rules.review(original,channel:style.rawValue,proposal:nil,voice:style.practiceStyle)
        clearPreview()
        if !warning.isEmpty { notice = "Keep the original. This edit needs a closer look."; return }
        if original.utf8.elementsEqual(after.utf8) { notice = "Already fits this style."; return }
        guard let editor else { notice = "Focus the draft, then try again."; return }
        notice = ""
        window?.makeFirstResponder(nil)
        field.isEditable = false
        shownAtRevision = editor.revision
        preview = InkPreview(version:version,before:original,after:after,anchor:nil)
    }

    private func clearPreview() {
        version &+= 1
        if preview != nil { preview = nil }
        shownAtRevision = nil
        displayedAt = nil
        visibleEdit = false
        if !field.isEditable { field.isEditable = true }
    }

    func reveal(_ item:InkPreview, presentation stamp:UInt64? = nil) {
        if let stamp {
            guard stamp == presentation, transcript?.version == item.version else { return }
        } else {
            guard preview?.version == item.version else { return }
        }
        guard !comparingLive, !visibleEdit else { return }
        displayedAt = ProcessInfo.processInfo.systemUptime
        visibleEdit = true
    }

    private func clearTranscript() {
        guard transcript != nil else { return }
        transcript = nil
        comparingLive = false
        targetLost = false
        displayedAt = nil
        visibleEdit = false
    }

    func compareTranscript(_ item:InkPreview, presentation stamp:UInt64) {
        guard stamp == presentation, transcript?.version == item.version, state?.inTransfer == false else { return }
        displayedAt = nil
        visibleEdit = false
        presentation &+= 1
        comparingLive.toggle()
    }

    func discardTranscript(_ item:InkPreview, presentation stamp:UInt64) {
        guard stamp == presentation, transcript?.version == item.version, state?.inTransfer == false else { return }
        clearTranscript()
        state?.hide()
        window?.makeFirstResponder(field)
    }

    func acceptTranscript(_ item:InkPreview, presentation stamp:UInt64) {
        guard stamp == presentation, let state, window?.isKeyWindow == true, !comparingLive, visibleEdit,
              state.canUse, transcript?.version == item.version,
              let final = state.padTranscript, final.version == item.version,
              final.after.utf8.elementsEqual(item.after.utf8) else { return }
        if targetLost {
            state.copy()
        } else {
            // Time can expire without a window or selection notification.
            guard state.destination?.hasCurrentAnchor == true else {
                loseTranscriptTarget()
                return
            }
            state.deliver(copyIfUnavailable:false)
        }
        // A failed transfer must leave the words accessible in full review.
        if !state.copiedAndHidden {
            clearTranscript()
            state.resized?()
        }
    }

    // A second keydown may have been queued before the replacement appeared.
    // Compare when it happened, even if AppKit only dispatches it much later.
    func handleReviewKey(_ event:NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command,.option,.control,.shift,.function]) == .command,
              let window, window.isKeyWindow,
              event.window === window || event.windowNumber == 0 else { return false }
        if event.isARepeat { return true }
        if let held = transcript {
            if let displayedAt, event.timestamp >= displayedAt { acceptTranscript(held,presentation:presentation) }
            return true
        }
        guard let item = preview else { return false }
        if let displayedAt, event.timestamp >= displayedAt { apply(item) }
        return true
    }

    func keep() {
        guard preview != nil else { return }
        clearPreview()
        window?.makeFirstResponder(field)
        notice = "Original kept."
    }

    func apply(_ item:InkPreview) {
        guard visibleEdit, preview?.version == item.version, item.version == version,
              let window, window.isKeyWindow, field.window === window, !live else { return }
        guard shownAtRevision == editor?.revision, field.string.utf8.elementsEqual(item.before.utf8) else {
            keep()
            notice = "Draft changed. Review it again."
            return
        }
        clearPreview()
        guard window.makeFirstResponder(field), field.isEditable, !field.hasMarkedText(),
              field.string.utf8.elementsEqual(item.before.utf8) else {
            notice = "Draft changed. Review it again."
            return
        }
        field.breakUndoCoalescing()
        let range = NSRange(location:0,length:item.before.utf16.count)
        // A replacement must snapshot the whole original selection, even
        // when dictation placed a single caret at the end of the draft.
        field.setSelectedRange(range)
        field.insertText(item.after,replacementRange:range)
        field.breakUndoCoalescing()
        field.undoManager?.setActionName("Apply edit")
        undoable = field.undoManager?.canUndo == true
        if field.string.utf8.elementsEqual(item.after.utf8) {
            appliedEdit = item
            notice = "Edit applied."
        } else {
            notice = "Check the draft."
        }
    }

    func handleEditUndo(_ event:NSEvent) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z",
              event.modifierFlags.intersection([.command,.option,.control,.shift,.function]) == .command,
              let window, window.isKeyWindow, field.window === window,
              event.window === window || event.windowNumber == 0, appliedEdit != nil,
              !live, preview == nil, !field.hasMarkedText() else { return false }
        if !event.isARepeat { undo() }
        return true
    }

    func undo() {
        guard transcript == nil else { return }
        guard !live, preview == nil, let window, window.isKeyWindow, field.window === window,
              window.makeFirstResponder(field), !field.hasMarkedText(), field.isEditable,
              let manager = field.undoManager, manager.canUndo else { return }
        let applied = appliedEdit.flatMap { item in field.string.utf8.elementsEqual(item.after.utf8) ? item : nil }
        appliedEdit = nil
        manager.undo()
        // AppKit may undo both Stop and Apply in one automatic event group.
        // Never close a group owned by AppKit. If that group took the Pad
        // all the way back to empty, restore the verified pre-Apply text as
        // one undoable insertion. Never replace unrelated or later writing.
        if let applied, !applied.before.isEmpty, field.string.isEmpty, !live, preview == nil,
           window.isKeyWindow, window.firstResponder === field, field.window === window,
           !field.hasMarkedText(), field.isEditable {
            field.breakUndoCoalescing()
            field.insertText(applied.before,replacementRange:NSRange(location:0,length:0))
            field.breakUndoCoalescing()
            manager.setActionName("Draft")
        }
        undoable = field.undoManager?.canUndo == true
        if let applied, !field.string.utf8.elementsEqual(applied.before.utf8) {
            notice = "Check the restored draft."
            return
        }
        notice = "Undone."
    }
}

private struct PadEditor: NSViewRepresentable {
    let view: NSScrollView
    func makeNSView(context:Context) -> NSScrollView { view }
    func updateNSView(_ nsView:NSScrollView, context:Context) {}
}

private struct PadView: View {
    @ObservedObject var pad:ProsePad
    @ObservedObject var model:BarState
    let blue = Color(red:68/255,green:87/255,blue:196/255)
    var body: some View {
        let stamp = pad.presentation
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                ProseMark(size:25)
                Text("Prose Pad").font(.system(size:17,weight:.semibold))
                Spacer()
                Picker("Style",selection:Binding(get:{pad.style},set:{pad.select($0)})) {
                    ForEach([Channel.messages,.email,.slack],id:\.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:286)
                    .disabled(pad.live || pad.transcript != nil)
            }.padding(.bottom,21)
            Divider()
            HStack(spacing:6) {
                Text(pad.transcript != nil ? (pad.comparingLive ? "Live words" : "Final transcript") :
                     (pad.preview != nil ? "Suggested edit" : "Draft")).fontWeight(.medium)
                Spacer()
                if let item = pad.transcript {
                    if item.before != item.after {
                        Button(pad.comparingLive ? "Show final transcript" : "Compare live words") {
                            pad.compareTranscript(item,presentation:stamp)
                        }.buttonStyle(.plain).foregroundStyle(blue)
                    } else {
                        Text("Waiting for your approval")
                    }
                } else if pad.live {
                    HStack(spacing:6) {
                        Text(model.stage == .finishing ? "Checking words…" : model.stage == .requesting ? "Starting…" : "Listening")
                        Text(String(format:"%d:%02d",model.elapsed/60,model.elapsed%60)).monospacedDigit()
                    }.foregroundStyle(blue)
                } else {
                    Text(pad.preview == nil ? "Cleared when you close this window" : "Your draft is unchanged")
                }
            }
            .font(.system(size:12)).foregroundStyle(.secondary).padding(.top,22).padding(.bottom,6)
            ZStack(alignment:.topLeading) {
                PadEditor(view:pad.scroll)
                    .opacity(pad.preview == nil && pad.transcript == nil ? 1 : 0)
                    .allowsHitTesting(pad.preview == nil && pad.transcript == nil)
                    .accessibilityHidden(pad.preview != nil || pad.transcript != nil)
                if pad.empty && !pad.live && pad.transcript == nil {
                    Text("Type, paste or dictate a sentence…")
                        .font(.system(size:20)).foregroundStyle(.tertiary)
                        .padding(.top,7).padding(.leading,2).allowsHitTesting(false)
                }
                if let ink = pad.liveInk, pad.live, model.recording {
                    let p = pad.offset(for:ink.tail)
                    let depth = ink.step*CGFloat(ink.rows.count)
                    if !ink.rows.isEmpty {
                        Canvas { g, _ in
                            for (i,row) in ink.rows.enumerated() {
                                let letters = Text(verbatim:row).font(.system(size:ink.tail.pointSize))
                                    .foregroundColor(.primary)
                                g.draw(letters,at:CGPoint(x:0,y:ink.tail.frame.height/2+ink.step*CGFloat(i)-0.35),
                                       anchor:.leading)
                            }
                        }
                        .frame(width:ink.tail.frame.width,height:depth)
                        .background(Color(nsColor:.textBackgroundColor))
                        .offset(x:p.x,y:p.y).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    InkAtCaret(model:model,line:ink.tail)
                        .offset(x:p.x,y:p.y+depth).allowsHitTesting(false)
                        .accessibilityValue(ink.source)
                }
                if let item = pad.transcript {
                    if pad.comparingLive {
                        ScrollView {
                            Text(verbatim:item.before).font(.system(size:20)).lineSpacing(3)
                                .frame(maxWidth:.infinity,alignment:.topLeading)
                                .fixedSize(horizontal:false,vertical:true).padding(.top,7)
                        }.accessibilityLabel("Live transcript for comparison only")
                    } else {
                        PadSweep(item:item,caption:"Final transcript") { pad.reveal(item,presentation:stamp) }.id(stamp)
                    }
                } else if let item = pad.preview {
                    PadSweep(item:item) { pad.reveal(item) }.id(item.version)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).clipped()
            Divider()
            HStack(spacing:16) {
                if let item = pad.transcript {
                    Button("Discard") { pad.discardTranscript(item,presentation:stamp) }
                        .help("Discard this dictation and leave the draft untouched")
                    Text(pad.comparingLive ? "Only the final transcript can be inserted." :
                         pad.targetLost ? "The original position is unavailable. Copy the text to paste it." :
                         model.message.isEmpty ? "Check the wording before inserting." : model.message)
                        .font(.system(size:12)).foregroundStyle(.secondary).lineLimit(3)
                    Spacer(minLength:4)
                    Button(pad.targetLost ? "Copy  ⌘↩" : "Insert  ⌘↩") { pad.acceptTranscript(item,presentation:stamp) }
                        .buttonStyle(.borderedProminent).disabled(!pad.visibleEdit || !model.canUse || pad.comparingLive)
                        .help(pad.targetLost ? "Copy the final transcript." : "Insert at the original position if it is still available.")
                } else if let item = pad.preview {
                    Button("Keep original") { pad.keep() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Apply edit") { pad.apply(item) }
                        .buttonStyle(.borderedProminent).disabled(!pad.visibleEdit)
                        .keyboardShortcut(.return,modifiers:.command)
                } else {
                    if pad.empty && !pad.live {
                        Button("Try an example") { pad.sample() }
                    } else if pad.undoable && !pad.live {
                        Button("Undo") { pad.undo() }.keyboardShortcut("z",modifiers:.command)
                    }
                    Text(pad.notice).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength:6)
                    if !pad.empty && !pad.live {
                        Button("Review edit") { pad.review() }.keyboardShortcut(.return,modifiers:.command)
                    }
                    Button {
                        if pad.live { model.finish() } else { pad.listen() }
                    } label: {
                        HStack(spacing:7) {
                            Image(systemName: pad.live ? "stop.fill" : "mic.fill")
                            Text(pad.live ? (model.stage == .finishing ? "Checking" : "Stop") : "Dictate")
                            if model.availableShortcut && !pad.live { Text("⌥⇧Space").foregroundStyle(.white.opacity(0.84)) }
                        }
                    }.buttonStyle(.borderedProminent)
                        .disabled(pad.live ? model.stage == .finishing : !model.canBegin)
                }
            }.controlSize(.large).padding(.top,17)
        }
        .padding(.horizontal,32).padding(.top,41).padding(.bottom,24)
        .frame(minWidth:600,minHeight:342)
        .background(Color(nsColor:.textBackgroundColor)).tint(blue)
    }
}
