import AppKit
import SwiftUI
import InputMethodKit

private let accent = Color(red: 0.76, green: 0.81, blue: 1)
private let ember = Color(red: 1, green: 0.67, blue: 0.54)
private let ink = Color(red: 0.08, green: 0.09, blue: 0.14)

struct ActionStyle: ButtonStyle {
    var color: Color?
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 13).frame(height: 32)
            .foregroundStyle(color == nil ? Color.white : ink)
            .background(color ?? Color.white.opacity(0.095), in: Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct BarView: View {
    @ObservedObject var model: BarState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var typing: Bool
    @State private var statusAttempt = 0
    private var dictationLabel: String {
        model.useAPIForSpeech
            ? "Start dictation. Stopping sends the transcript to Prose API for editing."
            : "Start on-device dictation"
    }
    private var reviewHint: String {
        let notes = [model.message,model.warning].filter { !$0.isEmpty }
        if !notes.isEmpty { return notes.joined(separator:" ") }
        if let destination = model.destination {
            return "Insert in \(destination.label). If the caret moved, Prose copies instead."
        }
        return model.panelIsKey ? "Check your selection after copying, then press ⌘V to paste." :
                                  "Click Prose to use its shortcut. Check your selection before pasting."
    }

    private func icon(_ system: String, _ title: String, _ color: Color? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(color == nil ? .white : ink)
                .background(color ?? .white.opacity(0.08), in: Circle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var review: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                ProseMark(size:34)
                Text("Prose").font(.system(size:17,weight:.semibold))
                Button("My voice") { model.openVoice?() }
                    .buttonStyle(.plain).foregroundStyle(accent).font(.caption)
                    .help("Personalize \(model.appName) · \(model.channel.label)")
                Spacer()
                if model.canBegin {
                    icon("mic.fill", dictationLabel, accent) { model.begin() }
                }
                Picker("Channel",selection: Binding(get:{model.channel},set:{ model.channel=$0;model.regenerate() })) {
                    ForEach(Channel.allCases,id:\.self){ c in Text(c.label).tag(c) }
                }.labelsHidden().frame(width:130).accessibilityLabel("Channel")
                icon("xmark", "Discard and hide") { model.hide() }
            }
            HStack {
                Text("Your words").foregroundStyle(.secondary)
                Spacer()
                if model.pausePreview != nil {
                    Button("Preview cleanup") { model.previewPauses() }.buttonStyle(.plain).foregroundStyle(accent)
                        .help("Preview a local edit of hesitations and repeats. The original stays above.")
                }
                if model.canUndo {
                    Button("Undo") { model.undo() }.buttonStyle(.plain).foregroundStyle(accent)
                }
            }.font(.system(size:12,weight:.medium))
            TextEditor(text: Binding(get:{model.original},set:model.update))
                .focused($typing)
                .font(.system(size:16)).scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .padding(7).frame(height:87)
                .background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                .accessibilityLabel("Your words")
                .onAppear { typing = !model.hasText }
            HStack {
                Text(model.fromAPI ? "Prose API suggestion" : model.proposal == model.original ? "As written" : "Local suggestion")
                    .font(.system(size:12,weight:.medium)).foregroundStyle(accent)
                Spacer()
                if !model.proposal.utf8.elementsEqual(model.original.utf8) || !model.warning.isEmpty {
                    Button("Keep original") { model.keep() }.buttonStyle(.plain).font(.caption)
                }
            }
            ScrollView {
                Text(model.hasText ? model.proposal : "Type or paste in Your words to see a suggestion.")
                    .font(.system(size:16)).foregroundStyle(model.hasText ? .white : Color.secondary)
                    .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:65)
            ScrollView {
                Text(reviewHint)
                    .font(.system(size:12)).foregroundStyle(model.warning.isEmpty ? .secondary : ember)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:34)
            HStack(spacing:8) {
                Button("Prose API…") { model.reviewAPI() }.buttonStyle(ActionStyle())
                    .help("Preview this request. No writing leaves until you confirm.")
                    .disabled(!model.hasText || model.original.utf16.count>12000)
                Spacer()
                if model.destination != nil {
                    Button("Copy") { model.copy() }.buttonStyle(ActionStyle()).disabled(!model.canUse)
                }
                Button { model.deliver() } label: {
                    HStack(spacing:9) {
                        Text(model.destination == nil ? "Copy & hide" : "Insert")
                        if model.panelIsKey {
                            Text("⌘↩").font(.system(size:13,weight:.semibold)).opacity(0.7)
                                .accessibilityLabel("Command Return")
                        }
                    }
                }.buttonStyle(ActionStyle(color:accent))
                    .help("Insert at the saved caret if possible. Otherwise copy and hide.")
                    .disabled(!model.canUse).opacity(model.canUse ? 1 : 0.4)
            }
        }.frame(width:393).padding(8)
    }

    private var confirm: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Ask Slashy for an edit?")
                .font(.system(size:20,weight:.semibold))
            Text(model.sessionKeyActive ?
                 "The draft below and editing instructions go directly to Slashy using your session key. Charges may apply. Audio stays on this Mac." :
                 "The text below and editing instructions go to Slashy. Charges may apply. Use only a trusted connector on 127.0.0.1:8765. Prose can’t verify which app is listening there. Audio stays on this Mac.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("\(model.channel.label)  ·  Natural  ·  \(model.sampleCount) voice samples").font(.subheadline).foregroundStyle(accent)
            ScrollView {
                Text(model.approved?.text ?? "").font(.system(size:16)).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:104).padding(10).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
            Text(model.connectorStatus.label)
                .font(.system(size:13,weight:.medium))
                .foregroundStyle(model.connectorStatus == .configured ? accent : .white)
                .fixedSize(horizontal:false,vertical:true)
                .task(id: statusAttempt) { await model.refreshConnector() }
            HStack {
                Button("Cancel") { model.cancelAPI() }.buttonStyle(ActionStyle())
                Spacer()
                if model.connectorStatus == .checking {
                    ProgressView().controlSize(.small)
                } else if model.connectorStatus == .configured {
                    Button("Send for editing") { model.sendApproved() }.buttonStyle(ActionStyle(color:accent))
                } else {
                    Button("API key…") { model.cancelAPI(); model.openSettings?() }.buttonStyle(ActionStyle())
                    Button("Check again") { statusAttempt += 1 }.buttonStyle(ActionStyle())
                }
            }
        }.frame(width:393).padding(8)
    }

    var body: some View {
        if model.inlineTyping {
            InlineDraft(model: model)
        } else if let item = model.preview {
            InkReview(model:model, item:item).id(item.version)
        } else if let line = model.ink, model.showsMark {
            InkAtCaret(model:model, line:line)
        } else if model.showsMark {
            DictationBar(model: model)
        } else {
            expanded
        }
    }

    private var expanded: some View {
        Group {
            switch model.stage {
            case .check: LiveCheckView(check:model.liveCheck) { model.reset() }
            case .review: review
            case .confirm: confirm
            default: EmptyView()
            }
        }
        .padding(.horizontal,13).padding(.vertical,11)
        .foregroundStyle(.white).tint(accent)
        .background(ink,in:RoundedRectangle(cornerRadius:27,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:27,style:.continuous).stroke(.white.opacity(0.18)))
        .shadow(color:.black.opacity(0.28),radius:9,y:5).padding(14)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:model.stage)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
    }
}

// Handle the whole gesture inside Prose. Waiting for key-up prevents a held
// Return from repeating in the destination after the panel hides.
final class ProseApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if let panel = keyWindow as? BarPanel, panel.handleCopyKey(event) { return }
        // The same chord opens a Pad review and approves the displayed edit.
        // A held key must never turn that first gesture into a second one.
        if event.type == .keyDown, event.modifierFlags.contains(.command),
           let keyWindow, keyWindow === ProsePad.shared.window,
           ProsePad.shared.handleReviewKey(event) || ProsePad.shared.handleEditUndo(event) { return }
        super.sendEvent(event)
    }
}

final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { review?.inlineTyping == true || review?.showsMark != true }
    override var canBecomeMain: Bool { false }
    var escape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { escape?() }
    private weak var review: BarState?
    private var heldReturns = Set<UInt16>()
    private var onRelease: (() -> Void)?

    convenience init(model: BarState, fullMotionFilm:Bool = false) {
        self.init(contentRect: .zero, styleMask: [.nonactivatingPanel,.borderless],
                  backing:.buffered, defer:false)
        review = model
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let host = NSHostingView(rootView: BarView(model:model).environment(\.fullMotionFilm,fullMotionFilm))
        host.sizingOptions = []
        contentView = host
    }

    override func becomeKey() {
        super.becomeKey()
        review?.panelTookFocus()
    }
    override func resignKey() {
        heldReturns.removeAll()
        review?.returnHeld = false
        onRelease = nil
        review?.panelIsKey = false
        super.resignKey()
    }

    func handleCopyKey(_ event: NSEvent) -> Bool {
        guard isVisible, isKeyWindow, event.type == .keyDown || event.type == .keyUp,
              event.window === self || event.windowNumber == 0 else { return false }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if !heldReturns.isEmpty {
            if heldReturns.contains(event.keyCode) {
                if event.type == .keyUp {
                    heldReturns.remove(event.keyCode)
                    if heldReturns.isEmpty {
                        let perform = onRelease
                        onRelease = nil
                        review?.returnHeld = false
                        perform?()
                    }
                }
                return true
            }
            if event.type == .keyDown {
                onRelease = nil
                if isReturn {
                    heldReturns.insert(event.keyCode)
                    return true
                }
            }
        }
        let modifiers = event.modifierFlags.intersection([.command,.option,.control,.shift,.function])
        guard event.type == .keyDown, modifiers == .command, isReturn else { return false }
        // Consume this chord even during confirmation, warnings and dictation.
        // It must never become a newline or activate an API action.
        if !event.isARepeat {
            heldReturns.insert(event.keyCode)
            onRelease = review?.approvalIsCurrent(event.timestamp) == true ? review?.prepareCopy() : nil
            review?.returnHeld = true
        }
        return true
    }
}

@MainActor final class BarDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = BarState()
    private var panel: BarPanel!
    private var item: NSStatusItem!
    private var hotKey: GlobalShortcut?
    private var inputServer: IMKServer?
    private var notice: NSPanel?
    private var noticeNumber = 0
    private var settingsOpen = false
    private var welcome: SetupWindow?
    private var hostChoice: NSMenuItem?
    private var offeredHost: (pid_t,String,String)?
    private let motion = MarkWindowMotion()
    private var anchored = false
    private var markScreen: NSScreen?

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.loadAccount()
        if let connection = Bundle.main.object(forInfoDictionaryKey:"InputMethodConnectionName") as? String {
            inputServer = IMKServer(name:connection,bundleIdentifier:Bundle.main.bundleIdentifier)
        }
        state.capture = { ProsePad.capture() }
        state.receipt = { [weak self] note in self?.showReceipt(note) }
        state.showInk = { [weak self] target, line, before, after in
            self?.finishInk(target, line:line, before:before, after:after)
        }
        state.openSettings = { [weak self] in self?.settings() }
        state.openVoice = { [weak self] in self?.voice() }
        let edit = NSMenu(title:"Edit")
        for (title,action,key) in [("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),
                                    ("Select All","selectAll:","a"),("Undo","undo:","z")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem())
        let editMenu = NSMenuItem()
        editMenu.submenu = edit
        appMenu.addItem(editMenu)
        NSApp.mainMenu = appMenu
        let window = BarPanel(model:state)
        panel = window
        window.escape = { [weak self] in
            guard let self else { return }
            switch self.state.stage {
            case .confirm, .sending: self.state.cancelAPI()
            case .review: self.panel.orderOut(nil)
            default: self.state.hide()
            }
        }
        state.resized = { [weak self] in self?.layout() }
        state.typeInMark = { [weak self] in self?.typeDraft() }
        state.hidePanel = { [weak self, weak window] in
            self?.motion.stop()
            window?.orderOut(nil)
            self?.state.ink = nil
        }
        hotKey = GlobalShortcut { [weak self] in self?.toggle() }
        state.availableShortcut = hotKey != nil
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let file = Bundle.main.url(forResource: "Prose", withExtension: "tiff"),
           let mark = NSImage(contentsOf: file) {
            mark.isTemplate = true
            mark.size = NSSize(width: 18, height: 18)
            mark.accessibilityDescription = "Prose Bar"
            item.button?.image = mark
        } else {
            item.button?.image = NSImage(systemSymbolName:"waveform", accessibilityDescription:"Prose Bar")
        }
        let menu = NSMenu()
        for (title,selector) in [("Show Prose",#selector(show)),("Start or stop dictation",#selector(toggle)),
                                  ("Set up Prose…",#selector(setup)),("Type a draft",#selector(typeDraft)),("Open Prose Pad",#selector(pad)),
                                  ("My voice for this app…",#selector(voice)),("Vocabulary for this app…",#selector(vocabulary)),("Dictation & Prose API…",#selector(settings)),
                                  ("Test on this Mac…",#selector(testHere)),("Timing & accuracy…",#selector(timing)),("Discard draft",#selector(discard)),
                                  ("Quit Prose Bar",#selector(quit))] {
            let action = menu.addItem(withTitle:title,action:selector,keyEquivalent:"")
            action.target = self
        }
        let optIn = NSMenuItem(title:"Try direct insertion",action:#selector(toggleHost),keyEquivalent:"")
        optIn.target = self
        hostChoice = optIn
        menu.insertItem(optIn,at:5)
        menu.delegate = self
        item.menu = menu
        if !UserDefaults.standard.bool(forKey:"ProseSetupComplete") || CommandLine.arguments.contains("--setup") {
            setup()
            // The hosted installer test launches the actual installed app.
            // Return a readiness receipt containing no documents or identifiers.
            if let i = CommandLine.arguments.firstIndex(of:"--verify-window"),
               CommandLine.arguments.contains("--setup"), i + 1 < CommandLine.arguments.count,
               let uuid = UUID(uuidString:CommandLine.arguments[i+1]) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.65) { [weak self] in
                    guard let self, self.inputServer != nil, self.welcome != nil,
                          NSApp.windows.contains(where:{ $0.isVisible && $0.title == "Set up Prose" }) else { return }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("prose-ci-"+uuid.uuidString)
                    let status = "setup visible, server ready, " + (self.hotKey == nil ? "shortcut busy" : "shortcut registered")
                    try? Data(status.utf8).write(to:url,options:.withoutOverwriting)
                }
            }
        } else {
            if state.streaming && SpeechModel.shared.precision {
                Task { await SpeechModel.shared.prepareAtLaunch() }
            }
            show()
        }
    }

    func menuWillOpen(_ menu:NSMenu) {
        offeredHost = nil
        hostChoice?.isHidden = true
        guard !settingsOpen, state.canBegin,
              let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, let path = app.bundleURL?.path,
              MacClient.canOptIn(id,path:path) else { return }
        offeredHost = (app.processIdentifier,id,path)
        hostChoice?.title = "Try direct insertion in " + (app.localizedName ?? id)
        hostChoice?.toolTip = "Allow local field checks for this app. Unverifiable fields still use Copy & Hide."
        hostChoice?.state = MacClient.eligible(id,path:path) ? .on : .off
        hostChoice?.isHidden = false
    }
    @objc private func toggleHost() {
        guard !settingsOpen, state.canBegin, let (pid,id,path) = offeredHost,
              let now = NSWorkspace.shared.frontmostApplication, now.processIdentifier == pid,
              now.bundleIdentifier == id, now.bundleURL?.path == path else { return }
        MacClient.toggleOptIn(id,path:path)
        offeredHost = nil
        showReceipt(MacClient.eligible(id,path:path) ? "Direct insertion enabled where verified" : "Using Copy & Hide")
    }
    @objc func setup() {
        if let welcome { welcome.present(); return }
        guard !settingsOpen, !state.inTransfer, state.canBegin || state.stage == .review else { return }
        settingsOpen = true
        if state.copiedAndHidden { state.reset() }
        let holdingDraft = !state.canBegin
        if holdingDraft { state.detachDestination() }
        panel.orderOut(nil)
        let intro = SetupWindow(state:state) { [weak self] practice in
            guard let self else { return }
            self.settingsOpen = false
            self.welcome = nil
            if holdingDraft { self.state.message = "Your draft is still here. Copy it when you’re ready." }
            else if practice { self.pad() }
            self.show()
        }
        welcome = intro
        intro.present()
    }

    @objc func show() {
        if let welcome { welcome.present(); return }
        noticeNumber += 1
        notice?.orderOut(nil)
        notice = nil
        state.didShow()
        layout()
        if ProsePad.shared.transcript != nil {
            ProsePad.shared.window?.makeKeyAndOrderFront(nil)
            return
        }
        if ProsePad.shared.liveLine != nil && state.recording { return }
        if (state.showsMark && !state.inlineTyping) || state.stage == .check { panel.orderFrontRegardless() }
        else { panel.makeKeyAndOrderFront(nil) }
    }
    private func finishInk(_ target: Insertion, line: InkLine, before: String, after: String) {
        noticeNumber += 1
        let id = noticeNumber
        notice?.orderOut(nil)
        notice = nil
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, target.receiptCurrent else { return }
        let issued = ProcessInfo.processInfo.systemUptime
        // Only a confirmed delivery gets here. Don't block it on diffing,
        // geometry or animation. Suppress late results and abandoned sessions.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.noticeNumber == id, self.state.copiedAndHidden, !self.panel.isVisible,
                  target.receiptCurrent, ProcessInfo.processInfo.systemUptime-issued < 0.1,
                  let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(line.frame) }),
                  InkLine(text:after,anchor:line.anchor,visible:screen.visibleFrame,
                          empty:false,previous:nil) != nil else { return }
            let spans = InkDelta.ranges(from:before,to:after)
            guard !spans.isEmpty || before == after,
                  let rects = target.inkRects(spans),
                  let trace = InkTrace(rects:rects, anchor:line.anchor, visible:screen.visibleFrame),
                  self.noticeNumber == id, self.state.copiedAndHidden, !self.panel.isVisible,
                  ProcessInfo.processInfo.systemUptime-issued < 0.12 else { return }
            let toast = NSPanel(contentRect:trace.frame,styleMask:[.borderless,.nonactivatingPanel],
                                backing:.buffered,defer:false)
            toast.backgroundColor = .clear
            toast.isOpaque = false
            toast.hasShadow = false
            toast.level = .floating
            toast.ignoresMouseEvents = true
            toast.hidesOnDeactivate = false
            toast.collectionBehavior = [.fullScreenAuxiliary,.ignoresCycle]
            let view = NSHostingView(rootView:InkFinished(trace:trace,target:target,
                                          started:ProcessInfo.processInfo.systemUptime))
            view.sizingOptions = []
            toast.contentView = view
            self.notice = toast
            toast.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline:.now()+trace.duration) { [weak self] in
                guard let self, self.noticeNumber == id else { return }
                self.notice?.orderOut(nil)
                self.notice = nil
            }
        }
    }
    private func showReceipt(_ message:String) {
        noticeNumber += 1
        let current = noticeNumber
        notice?.orderOut(nil)
        let toast = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        toast.backgroundColor = .clear
        toast.isOpaque = false
        toast.level = .floating
        toast.ignoresMouseEvents = true
        toast.hidesOnDeactivate = false
        toast.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let copied = message.hasPrefix("Copied")
        let live = panel.frame.height == MarkLayout.height
        let width = max(live ? panel.frame.width : MarkLayout.height,
                        copied ? MarkText("Copied  ⌘V").width : MarkLayout.height)
        let screen = panel.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? panel.frame
        let left = live && anchored
        let x = left ? panel.frame.minX : panel.frame.midX - width/2
        let origin = NSPoint(x: max(visible.minX, min(visible.maxX - width, x)),
                             y: live ? panel.frame.minY : visible.minY + 14)
        let rect = NSRect(origin:origin, size:NSSize(width:width, height:MarkLayout.height))
        let content = NSHostingView(rootView: MarkReceipt(copied:copied, leadingEdge:left)
            .accessibilityElement().accessibilityLabel(message))
        content.sizingOptions = []
        toast.contentView = content
        toast.setFrame(rect, display:true)
        notice = toast
        toast.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline:.now() + (copied ? 1.3 : 0.44)) { [weak self] in
            guard let self, self.noticeNumber == current else { return }
            self.notice?.orderOut(nil)
            self.notice = nil
        }
    }
    private func layout() {
        if ProsePad.shared.layoutLive(state) {
            motion.stop()
            panel.orderOut(nil)
            return
        }
        guard !state.decidingDelivery else { return }
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if state.availableShortcut, let caret = state.markCaret, let target = state.destination, target.atEnd,
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(NSPoint(x:caret.midX,y:caret.midY)) }),
           let line = InkLine(text:state.original,anchor:caret,visible:screen.visibleFrame,
                              empty:target.emptyField,previous:state.ink,followEnd:true) {
            markScreen = screen
            anchored = true
            motion.stop()
            state.ink = line
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            if panel.frame != line.frame { panel.setFrame(line.frame,display:true) }
            return
        }
        let leavingLine = state.ink != nil
        if leavingLine { state.ink = nil }
        panel.ignoresMouseEvents = false
        if let item = state.preview {
            motion.stop()
            let area = item.anchor.flatMap { c in
                NSScreen.screens.first { $0.visibleFrame.contains(NSPoint(x:c.midX,y:c.midY)) }
            } ?? markScreen ?? pointerScreen
            panel.hasShadow = true
            panel.setFrame(item.frame(in:area?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:760)),
                           display:true)
            if !panel.isVisible { panel.orderFrontRegardless() }
            return
        }
        if state.showsMark {
            if state.stage == .idle { markScreen = nil }
            let caret = state.markCaret
            let near = caret.flatMap { rect in
                NSScreen.screens.first { $0.visibleFrame.contains(NSPoint(x:rect.midX, y:rect.midY)) }
            }
            if let old = markScreen, !NSScreen.screens.contains(old) { markScreen = nil }
            let screen = near ?? markScreen ?? pointerScreen
            if state.stage != .idle { markScreen = screen }
            let bounds = screen?.visibleFrame ?? NSRect(x:0, y:0, width:1024, height:760)
            let target = MarkLayout.frame(width: state.markWidth,
                                          caret: near == nil ? nil : caret, visible:bounds)
            anchored = near != nil
            panel.hasShadow = true
            let animate = !leavingLine && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            motion.place(panel, at:target, animated:animate)
            return
        }
        motion.stop()
        panel.hasShadow = false
        let size = state.stage == .check ? NSSize(width:444,height:382) : NSSize(width:465,height:446)
        let bounds = (markScreen ?? pointerScreen)?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:760)
        markScreen = nil
        anchored = false
        let origin=NSPoint(x:bounds.midX-size.width/2,y:bounds.minY+12)
        panel.setFrame(NSRect(origin:origin,size:size),display:true)
        // An asynchronous result must not take focus from the destination.
        if state.stage == .review && !panel.isVisible && !state.copiedAndHidden { panel.orderFrontRegardless() }
    }
    @objc func toggle() {
        guard !settingsOpen else { return }
        if ProsePad.shared.window?.isKeyWindow == true && ProsePad.shared.preview != nil { return }
        if state.stage == .check { state.reset(); show(); return }
        if state.canBegin { state.begin(); show() }
        else if state.recording { state.finish() }
        else if state.stage == .sending && state.ink != nil { state.cancelAPI(); show() }
        else { show() }
    }
    @objc func typeDraft() {
        guard !settingsOpen else { return }
        if ProsePad.shared.window?.isKeyWindow == true && ProsePad.shared.preview != nil { return }
        if state.canBegin { state.begin(typing:true, compact:true) }
        show()
    }
    @objc func pad() { guard !settingsOpen else { return }; ProsePad.shared.show(state:state) }
    @objc func vocabulary() {
        guard !settingsOpen, state.stage == .idle || state.stage == .review else { return }
        settingsOpen = true
        defer { settingsOpen = false }
        if state.canBegin {
            let host = NSWorkspace.shared.frontmostApplication
            state.chooseApp(host?.bundleIdentifier ?? "unknown",name:host?.localizedName ?? "This app")
        }
        state.editVocabulary()
    }
    @objc func voice() {
        guard !settingsOpen, state.stage == .idle || state.stage == .review else { return }
        settingsOpen = true
        defer { settingsOpen = false }
        if state.canBegin {
            let host = NSWorkspace.shared.frontmostApplication
            state.chooseApp(host?.bundleIdentifier ?? "unknown",name:host?.localizedName ?? "This app")
        }
        NSApp.activate()
        VoiceDialog().show(state)
    }
    @objc func testHere() {
        guard !settingsOpen, state.canBegin else { return }
        state.openLiveCheck()
        show()
    }
    @objc func timing() {
        guard !settingsOpen, state.stage == .idle || state.stage == .review else { return }
        settingsOpen = true
        defer { settingsOpen = false }
        state.showTiming()
    }
    @objc func settings() {
        guard !settingsOpen, !state.recording, state.stage != .sending, state.stage != .confirm else { return }
        settingsOpen = true
        defer { settingsOpen = false }
        ProseSettings.present(state)
        if state.stage == .review { show() }
    }
    @objc func discard() { state.reset(); show() }
    @objc func quit() { state.reset(); NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows flag: Bool) -> Bool {
        if let welcome { welcome.present(); return true }
        show()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { state.reset() }
}

@main
enum ProseBar {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--pad-check") || CommandLine.arguments.contains("--record-check") {
            let record = CommandLine.arguments.contains("--record-check")
            if record {
                guard ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else { exit(2) }
                SpeechModel.shared.configure(precision:ProcessInfo.processInfo.environment["PROSE_PRECISION"] == "1")
            }
            let app = ProseApplication.shared
            app.setActivationPolicy(.regular)
            DispatchQueue.main.async {
                Task { @MainActor in
                    let ok: Bool
                    if record { ok = await FilmCheck.run() } else { ok = await PadCheck.run() }
                    if ok { print("PASS  Window check complete") }
                    exit(ok ? 0 : 1)
                }
            }
            DispatchQueue.global().asyncAfter(deadline:.now()+(record ? 210 : 45)) { exit(2) }
            app.run()
            return
        }
        #if PROSE_LONG_TEST
        if CommandLine.arguments.contains("--long-check") {
            SpeechModel.shared.configure(precision:true)
            let app = ProseApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            Task { @MainActor in
                let passed = await LongCheck.run()
                exit(passed ? 0 : 1)
            }
            RunLoop.main.run(until:Date().addingTimeInterval(720))
            exit(2)
        }
        #endif
        #if PROSE_WINDOW_TEST
        if CommandLine.arguments.contains("--window-check") {
            Task { @MainActor in
                let passed = await WindowCheck.run()
                exit(passed ? 0 : 1)
            }
            RunLoop.main.run(until:Date().addingTimeInterval(420))
            exit(2)
        }
        #endif
        if CommandLine.arguments.contains("--passage-check") ||
            CommandLine.arguments.contains("--resume-check") ||
            CommandLine.arguments.contains("--stream-check") || CommandLine.arguments.contains("--speed-check")
            || CommandLine.arguments.contains("--accent-check") {
            SpeechModel.shared.configure(precision:ProcessInfo.processInfo.environment["PROSE_PRECISION"] == "1")
            let app = ProseApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            Task { @MainActor in
                let ok: Bool
                if CommandLine.arguments.contains("--passage-check") {
                    ok = await PassageCheck.run()
                } else if CommandLine.arguments.contains("--resume-check") {
                    ok = await ResumeCheck.run()
                } else if CommandLine.arguments.contains("--accent-check") {
                    ok = await AccentCheck.run()
                } else if CommandLine.arguments.contains("--speed-check") {
                    ok = await SpeedCheck.run()
                } else {
                    ok = await StreamingCheck.run()
                }
                exit(ok ? 0 : 1)
            }
            RunLoop.main.run(until:Date().addingTimeInterval(CommandLine.arguments.contains("--passage-check") ? 710 : 420))
            exit(2)
        }
        if CommandLine.arguments.contains("--speech-check") {
            if #available(macOS 26.0,*) {
                Task { @MainActor in
                    let ok = await ModernSpeech.syntheticCheck()
                    print(ok ? "PASS  SpeechAnalyzer recognized all five synthesized words." : "FAIL  SpeechAnalyzer did not return the expected final.")
                    exit(ok ? 0 : 1)
                }
                RunLoop.main.run(until:Date().addingTimeInterval(24))
            }
            exit(2)
        }
        if CommandLine.arguments.contains("--account-status") || CommandLine.arguments.contains("--final-pass") {
            ProseAccount.command(write:CommandLine.arguments.contains("--final-pass"))
            return
        }
        if CommandLine.arguments.contains("--api-path-check") {
            let app = ProseApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            APIPathCheck.run()
            return
        }
        if CommandLine.arguments.contains("--connector-status") {
            Task { @MainActor in
                let status = await ProseConnector().status()
                print(status.label)
                exit(status == .configured ? 0 : 2)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            exit(1)
        }
        if CommandLine.arguments.contains("--selection-check") {
            SelectionCheck.run()
            return
        }
        if CommandLine.arguments.contains("--input-check") {
            let app = ProseApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            guard NSClassFromString("ProseInputController") == ProseInputController.self,
                  let name = Bundle.main.object(forInfoDictionaryKey:"InputMethodConnectionName") as? String,
                  let server = IMKServer(name:name,bundleIdentifier:Bundle.main.bundleIdentifier) else {
                print("FAIL  Could not start an isolated input server.")
                exit(1)
            }
            withExtendedLifetime(server) { InputClientCheck.run() }
            print("PASS  Isolated input server started and resolved the packaged controller.")
            return
        }
        if CommandLine.arguments.contains("--layout-check") {
            let app = ProseApplication.shared
            app.setActivationPolicy(.prohibited)
            let model = BarState()
            let stages: [BarState.Stage] = [.idle,.check,.requesting,.listening,.finishing,.review,.confirm,.sending]
            for stage in stages {
                model.stage = stage
                model.panelIsKey = stage == .review
                model.original = stage == .idle ? "" : String(repeating: "I might be free Friday after 6. I can't promise anything. ", count: 3)
                model.regenerate()
                let view = NSHostingView(rootView: BarView(model:model))
                let fit = view.fittingSize
                print("Layout", stage, Int(fit.width), Int(fit.height))
                let limit: NSSize
                switch stage {
                case .idle: limit = NSSize(width:MarkLayout.height,height:MarkLayout.height)
                case .check: limit = NSSize(width:444,height:382)
                case .requesting,.listening,.finishing,.sending: limit = NSSize(width:MarkLayout.maximum,height:MarkLayout.height)
                default: limit = NSSize(width:465,height:446)
                }
                precondition(fit.width <= limit.width && fit.height <= limit.height)
            }
            let waiting = BarState()
            waiting.stage = .finishing
            waiting.useAPIForSpeech = true
            waiting.finishedSpeech(String(repeating:"Maybe Friday or next week. ",count:14),issue:nil,explicitlyStopped:true)
            precondition(waiting.automaticRequest)
            let fit = NSHostingView(rootView: BarView(model:waiting)).fittingSize
            waiting.cancelAPI()
            print("Layout automatic editing",Int(fit.width),Int(fit.height))
            precondition(fit.width <= MarkLayout.maximum && fit.height <= MarkLayout.height)
            return
        }
        if CommandLine.arguments.contains("--cleanup-check") {
            struct Fixture:Decodable { let id,source,target:String }
            struct Output:Decodable { let id,text:String }
            struct Report:Decodable {
                struct Score:Decodable { let predictions:[Output] }
                struct Scores:Decodable { let release:Score }
                let scores:Scores
            }
            let folder = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
            func load<T:Decodable>(_ name:String, as type:T.Type) -> T {
                let bytes = try! Data(contentsOf:folder.appendingPathComponent(name))
                return try! JSONDecoder().decode(T.self,from:bytes)
            }
            let fixtures = ["blind.json","holdout.json"].flatMap { load($0,as:[Fixture].self) }
            let expected = load("regression.json",as:Report.self).scores.release.predictions
            // These six cleanups now abstain. Check every individual output
            // against its archived prediction or an explicit unchanged source.
            let keep: Set<String> = ["b07","b44","r05","r15","r22","r33"]
            let rules = LocalRules()
            precondition(expected.count == fixtures.count && expected.count == 82)
            var exact = 0, controls = 0
            for (x,y) in zip(fixtures,expected) {
                let actual = rules.previewPauses(x.source,channel:"messages")
                precondition(x.id == y.id && actual == (keep.contains(x.id) ? x.source : y.text),
                             "Native preview mismatch for \(x.id)")
                if x.source == x.target { precondition(x.source == actual); controls += 1 }
                if actual == x.target { exact += 1 }
            }
            precondition(exact == 59 && controls == 41)
            struct Release:Decodable {
                struct Result:Decodable { let id,existing,preview:String }
                let predictions:[Result]
            }
            let cases = load("release-blind.json",as:[Fixture].self)
            let scores = load("release-regression.json",as:Release.self).predictions
            precondition(cases.count == 40 && scores.count == cases.count)
            var hits = 0
            for (x,y) in zip(cases,scores) {
                let current = rules.review(x.source,channel:"messages",proposal:nil).0
                let candidate = rules.previewPauses(x.source,channel:"messages")
                precondition(x.id == y.id && current == y.existing &&
                             candidate == (keep.contains(x.id) ? x.source : y.preview))
                if x.source == x.target { precondition(current == x.target && candidate == x.target) }
                if candidate == x.target { hits += 1 }
            }
            precondition(hits == 26)
            let fresh = load("evidence-holdout.json",as:[Fixture].self)
            precondition(fresh.count == 40)
            var freshHits = 0, kept = 0
            for item in fresh {
                let result = rules.previewPauses(item.source,channel:"messages")
                if result == item.target { freshHits += 1 }
                if item.source == item.target { precondition(result == item.source); kept += 1 }
            }
            precondition(freshHits == 33 && kept == 20)
            print("PASS  Preserved 20 controls and cleaned 13 pauses on the synthetic challenge.")
            let model = BarState()
            model.stage = .review
            model.update("Could you, um, check the oven?")
            let before = model.proposal
            precondition(model.pausePreview == "Could you check the oven?")
            model.previewPauses()
            precondition(model.original.contains("um") && model.proposal == "Could you check the oven?" && model.canUse)
            model.undo()
            precondition(model.proposal == before)
            model.previewPauses()
            model.reviewAPI()
            precondition(model.approved?.text == "Could you, um, check the oven?")
            model.cancelAPI()
            model.showResponse("Could you check the oven?")
            precondition(model.pausePreview == nil && model.fromAPI)
            print("PASS  Local preview scored 85/122 with all 61 controls preserved. Undo and API preview retained the original.")
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            Vocabulary.selfTest()
            DictationMetrics.selfTest()
            print("PASS  Timing boundaries and word error rate on synthetic speech transcripts.")
            checkVoices()
            let model=BarState()
            model.stage = .review
            model.channel = .email
            model.update("I am writing to ask if you could please send the report by Friday.")
            precondition(model.proposal=="Could you please send the report by Friday?" && model.canUse)
            model.reviewAPI()
            precondition(model.approved?.text == model.original && model.stage == .confirm && !model.canUse)
            model.cancelAPI()
            precondition(model.approved == nil && model.stage == .review)
            model.keep()
            precondition(model.proposal == model.original)
            model.undo()
            precondition(model.proposal.hasPrefix("Could you"))
            model.showResponse("Could you send the report by Monday?")
            precondition(!model.canUse && model.fromAPI)
            model.copy { _ in preconditionFailure("Blocked text reached Copy") }
            model.keep()
            precondition(model.canUse && !model.fromAPI)
            model.undo()
            precondition(!model.canUse && model.fromAPI && model.proposal.contains("Monday"))
            model.keep()
            model.showResponse("Could you send the report by Friday?")
            precondition(model.canUse && model.fromAPI)
            model.keep()
            model.undo()
            precondition(model.proposal == "Could you send the report by Friday?" && model.fromAPI)
            var hidden = 0
            model.hidePanel = { hidden += 1 }
            model.copy { _ in false }
            precondition(hidden == 0 && !model.canBegin)
            model.copy { $0 == "Could you send the report by Friday?" }
            precondition(hidden == 1 && model.canBegin && model.copiedAndHidden)
            model.copy { _ in preconditionFailure("Second copy while hidden") }
            model.didShow()
            precondition(!model.canBegin && model.fromAPI && model.proposal.contains("Friday"))
            let rules=LocalRules()
            for pair in [("What it is is a loose screw.", "What it is a loose screw."),
                         ("Please please leave the door open.", "Please leave the door open."),
                         ("We saw The The again.", "We saw The again."),
                         ("Which room were we in in May?", "Which room were we in May?"),
                         ("The last digits are five five.", "The last digits are five.")] {
                precondition(rules.previewPauses(pair.0,channel:"messages") == pair.0)
                precondition(rules.review(pair.0,channel:"messages",proposal:nil).0 == pair.0)
                precondition(!rules.review(pair.0,channel:"messages",proposal:pair.1).1.isEmpty)
            }
            precondition(rules.review("We saw The The again.",channel:"messages",proposal:"We saw The The again!").1.isEmpty)
            precondition(rules.review("Pack the the tent",channel:"messages",proposal:"Pack the tent").1.isEmpty)
            print("PASS  Protected grammatical repetition, emphasis, names and digits in the local and provider paths. Punctuation and accidental articles remain editable.")
            let lexical = rules.review("i will my house to Jo",channel:"messages",proposal:nil,
                                       voice:Channel.messages.practiceStyle)
            precondition(lexical.0.contains("will my house"))
            print("PASS  Preserved will when used as the main verb.")
            let danger=rules.review("I might come Friday.",channel:"messages",proposal:"I will come Friday.")
            precondition(!danger.1.isEmpty)
            model.reset()
            precondition(model.original.isEmpty && model.stage == .idle)
            print("PASS  Bundled engine, local suggestion, confirmation cancellation, keep, undo, commitment check, simulated Copy, resume and erase.")
            if CommandLine.arguments.count > 2 {
                struct Pair: Decodable {
                    let id, source, candidate: String
                    let risk: Bool
                }
                var total = 0
                for filename in CommandLine.arguments.dropFirst(2) {
                    let file = URL(fileURLWithPath: filename)
                    guard let data = try? Data(contentsOf: file),
                          let pairs = try? JSONDecoder().decode([Pair].self, from: data) else {
                        preconditionFailure("Cannot read synthetic comparison file")
                    }
                    for pair in pairs {
                        model.reset()
                        model.stage = .review
                        model.channel = .messages
                        model.update(pair.source)
                        model.showResponse(pair.candidate)
                        precondition(model.fromAPI && model.canUse == !pair.risk, "Wrong decision for \(pair.id)")
                        model.keep()
                        precondition(model.canUse && model.proposal == pair.source)
                        model.undo()
                        precondition(model.canUse == !pair.risk && model.proposal == pair.candidate)
                        total += 1
                    }
                }
                precondition(total > 0)
                print("PASS  \(total) native comparisons through proposal, warning, keep and undo.")
            }
            return
        }
        let app=ProseApplication.shared
        let delegate=BarDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate=delegate
        withExtendedLifetime(delegate){ app.run() }
    }
}
