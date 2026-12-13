import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor final class SetupWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let wizard: FirstRun
    private var finished: ((Bool)->Void)?
    private var practice = false

    init(state:BarState, finished:@escaping (Bool)->Void) {
        wizard = FirstRun(state:state)
        self.finished = finished
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:596,height:504),
                          styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],
                          backing:.buffered,defer:false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "Set up Prose"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.contentView = NSHostingView(rootView:SetupView(wizard:wizard) { [weak self] pad in
            self?.practice = pad
            self?.window.close()
        })
        window.center()
    }
    func present() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func windowWillClose(_ notification:Notification) {
        wizard.cancel()
        // Closing without saving must leave the previous engine in place.
        SpeechModel.shared.configure(precision:wizard.state.streaming &&
            UserDefaults.standard.bool(forKey:"ProsePrecision"))
        let callback = finished
        finished = nil
        callback?(practice)
    }
}

// A permission sheet is outside the recording. Start the practice allowance
// on the first ready signal from the input, including a silent microphone.
@MainActor protocol PracticeSource: AnyObject {
    func startPractice(local:Bool, partial:@escaping (String)->Void, level:@escaping (Double)->Void,
                       completion:@escaping (String,String?)->Void)
    func finish()
    func cancel()
}

extension SpeechInput: PracticeSource {
    @MainActor func startPractice(local:Bool, partial:@escaping (String)->Void, level:@escaping (Double)->Void,
                                  completion:@escaping (String,String?)->Void) {
        start(streaming:local,partial:partial,level:level,completion:completion)
    }
}

@MainActor final class FirstRun: ObservableObject {
    let state: BarState
    @Published var page = 0
    @Published var local = true
    @Published var precision = true
    @Published var quick = true
    @Published var working = false
    @Published var note = ""
    @Published var selected = false
    @Published var canSelect = false
    @Published var requested = false
    private let keyboardID = "local.fieldnotes.inputmethod.ProseBar"
    @Published var sample = ""
    @Published var listening = false
    @Published private(set) var awaitingInput = false
    @Published var finishing = false
    @Published var measured = ""
    let meter = ProseMeter()
    private let audio: PracticeSource
    private let schedule: (TimeInterval,@escaping @MainActor ()->Void) -> Void
    private var timing = DictationMetrics()
    private var operation: Task<Void,Never>?
    private var attempt = 0

    init(state:BarState, audio:PracticeSource = SpeechInput(),
         schedule:@escaping (TimeInterval,@escaping @MainActor ()->Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline:.now()+delay) { work() }
         }) {
        self.state = state
        self.audio = audio
        self.schedule = schedule
        if UserDefaults.standard.bool(forKey:"ProseSetupComplete") {
            local = state.streaming
            quick = state.verbatim
        }
        refreshSource()
    }

    func refreshSource() {
        selected = KeyboardChoice.currentID() == keyboardID
        canSelect = !selected && KeyboardChoice.source(keyboardID,selectable:true) != nil
        if page == 2 && (selected || canSelect) { note = "" }
    }

    // No background selection, retries, or copied settings. A pending request
    // can become selectable after the system permission sheet is dismissed.
    func enableInsertion() {
        let manual = "In Keyboard settings, open Text Input → Edit. Add Prose Bar under English, then choose it from the input menu."
        refreshSource()
        guard !selected, page == 2, !working, !listening, !finishing,
              let original = KeyboardChoice.currentID() else { return }
        guard Bundle.main.bundleIdentifier == keyboardID,
              let library = FileManager.default.urls(for:.libraryDirectory,in:.userDomainMask).first,
              library.appendingPathComponent("Input Methods/Prose Bar.app").resolvingSymlinksInPath().path ==
                  Bundle.main.bundleURL.resolvingSymlinksInPath().path else {
            note = "Install Prose Bar for this account before enabling it."
            return
        }
        if !canSelect {
            guard !requested, let source = KeyboardChoice.source(keyboardID,selectable:false) else {
                note = manual
                return
            }
            requested = true
            guard TISEnableInputSource(source) == noErr else {
                note = "Prose can still copy your draft. " + manual
                return
            }
            refreshSource()
        }
        if selected { return }
        guard let enabled = KeyboardChoice.source(keyboardID,selectable:true) else {
            note = "If macOS asks, choose whether to allow Prose. Then click Check. " + manual
            return
        }
        guard NSApp.isActive, KeyboardChoice.currentID() == original else {
            note = "Click Select to switch to Prose Bar when you’re ready."
            return
        }
        let status = TISSelectInputSource(enabled)
        refreshSource()
        note = status == noErr && selected ? "Try an empty line in TextEdit after setup." : manual
    }

    func prepare() {
        guard !working else { return }
        if !local { page = 1; note = ""; return }
        SpeechModel.shared.configure(precision:precision)
        working = true
        note = "Preparing English speech on this Mac. The first download can take a few minutes."
        operation = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                try await SpeechModel.shared.prepare()
                guard let self, !Task.isCancelled else { return }
                self.working = false
                self.note = ""
                self.page = 1
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.working = false
                self.note = "Couldn’t load Parakeet. Check your internet connection and disk space, then retry or choose Apple Speech."
            }
        }
    }

    func cancel() {
        attempt &+= 1
        operation?.cancel()
        operation = nil
        if working { SpeechModel.shared.unload() }
        working = false
        audio.cancel()
        meter.clear()
        listening = false
        awaitingInput = false
        finishing = false
        sample = ""
        measured = ""
        note = ""
    }

    func practice() {
        if listening {
            guard !finishing else { return }
            if awaitingInput { cancel(); return }
            finishing = true
            timing.stop()
            audio.finish()
            return
        }
        cancel()
        let id = attempt
        listening = true
        awaitingInput = true
        note = "Waiting for microphone access…"
        audio.startPractice(local:local, partial:{ [weak self] text in
            guard let self, self.attempt == id, self.listening, !self.awaitingInput else { return }
            self.sample = text
            if !text.isEmpty { self.timing.partial() }
        }, level:{ [weak self] value in
            guard let self, self.attempt == id, self.listening, !self.finishing else { return }
            if self.awaitingInput {
                self.awaitingInput = false
                self.timing.begin()
                self.note = "Listening…"
                self.schedule(15) { [weak self] in
                    guard let self, self.attempt == id, self.listening, !self.finishing else { return }
                    self.practice()
                }
            }
            self.meter.receive(value)
        }, completion:{ [weak self] text,issue in
            guard let self, self.attempt == id, self.listening else { return }
            self.sample = text
            self.listening = false
            self.awaitingInput = false
            self.finishing = false
            self.meter.clear()
            if let issue { self.note = issue; return }
            self.timing.final()
            self.note = "Practice only. Nothing was copied, inserted or sent."
            self.measured = self.timing.summary
        })
    }

    func save() {
        UserDefaults.standard.set(local && precision, forKey:"ProsePrecision")
        SpeechModel.shared.configure(precision:local && precision)
        state.setEngine(streaming:local)
        state.setVerbatim(quick)
        state.useAPIForSpeech = false
        state.reviewFirst = false
        UserDefaults.standard.set(false,forKey:"EditDictationWithProse")
        UserDefaults.standard.set(false,forKey:"ReviewDictation")
        UserDefaults.standard.set(true,forKey:"ProseSetupComplete")
    }
}

@MainActor struct SetupView: View {
    @ObservedObject var wizard: FirstRun
    @ObservedObject private var engine = SpeechModel.shared
    let done: (Bool)->Void
    private let tint = Color(red:0.28,green:0.35,blue:0.81)
    init(wizard:FirstRun,done:@escaping (Bool)->Void) {
        self.wizard = wizard
        self.done = done
    }
    private func openPane(_ pane:String) {
        guard let url = URL(string:"x-apple.systempreferences:" + pane) else { return }
        if !NSWorkspace.shared.open(url) { wizard.note = "Open System Settings from the Apple menu." }
    }

    private func choice(_ name:String,_ detail:String,_ picked:Bool,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:14) {
                Image(systemName:picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size:20)).foregroundStyle(picked ? tint : Color.secondary)
                VStack(alignment:.leading,spacing:4) {
                    Text(name).font(.system(size:15,weight:.semibold))
                    Text(detail).font(.system(size:13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
            }.padding(15)
             .background(picked ? tint.opacity(0.08) : Color.secondary.opacity(0.045),in:RoundedRectangle(cornerRadius:12))
             .overlay(RoundedRectangle(cornerRadius:12).stroke(picked ? tint : .secondary.opacity(0.18)))
             .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(picked ? "Selected" : "Not selected")
    }
    @ViewBuilder private var bodyContent: some View {
        switch wizard.page {
        case 0:
            Text("Choose a voice engine").font(.system(size:28,weight:.semibold))
            Text("Dictate in English. Audio stays on this Mac. No account or API key required.")
            choice("Parakeet · English","Download once. Words appear as you speak, with no Apple Speech permission.",wizard.local) {
                wizard.local = true; wizard.note = ""
            }.disabled(wizard.working)
            if wizard.local {
                Text("Two local models download together. One previews live words. Parakeet TDT v3 listens to the full take before anything is inserted.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            choice("Apple Speech · US English","Use the on-device system recognizer and your app vocabulary.",!wizard.local) {
                wizard.local = false; wizard.note = ""
            }.disabled(wizard.working)
        case 1:
            Text("Try a sentence").font(.system(size:28,weight:.semibold))
            Text(wizard.local ? "Allow microphone access when asked. The local model listens for up to 15 seconds." :
                 "Allow microphone and speech recognition access. The sample stays in this window.")
            Text(wizard.sample.isEmpty ? "“I might be free Friday after six.”" : wizard.sample)
                .font(.system(size:20)).foregroundStyle(wizard.sample.isEmpty ? Color.secondary : Color.primary)
                .lineLimit(3).frame(maxWidth:.infinity,minHeight:80,alignment:.leading)
                .padding(.horizontal,15).background(tint.opacity(0.065),in:RoundedRectangle(cornerRadius:12))
            HStack {
                Button(wizard.finishing ? "Finishing…" : wizard.awaitingInput ? "Cancel" : wizard.listening ? "Stop" : "Try microphone") {
                    wizard.practice()
                }.disabled(wizard.finishing)
                Button("Microphone settings") { openPane("com.apple.preference.security?Privacy_Microphone") }
                if !wizard.local {
                    Button("Speech settings") { openPane("com.apple.preference.security?Privacy_SpeechRecognition") }
                }
            }
            if !wizard.measured.isEmpty { Text(wizard.measured).font(.caption.monospacedDigit()) }
        default:
            Text("Write in your apps").font(.system(size:28,weight:.semibold))
            Text(wizard.state.availableShortcut ? "Press ⌥ ⇧ Space to start. Press again to finish." :
                    "The shortcut is busy. Click the Prose mark to start and stop.")
            Picker("Dictation",selection:$wizard.quick) {
                Text("Type what I say").tag(true)
                Text("Review local edits").tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            Text(wizard.quick ? "Keep the final transcript exactly as recognized." :
                    "Review changed words before applying them. Unchanged words go straight through.")
                .font(.callout)
            HStack {
                Image(systemName:wizard.selected ? "checkmark.circle.fill" : "keyboard")
                Text(wizard.selected ? "Prose Bar is on" : "Direct typing").bold()
                Spacer()
                if !wizard.selected {
                    Button(wizard.canSelect ? "Select" : wizard.requested ? "Requested" : "Enable & select…") {
                        wizard.enableInsertion()
                    }.disabled(wizard.requested && !wizard.canSelect)
                }
                Button("Keyboard settings") { openPane("com.apple.Keyboard-Settings.extension") }
                Button("Check") { wizard.refreshSource() }
            }
            Text(wizard.selected ?
                "Dictate at an empty caret in compatible apps. If focus moves before insertion, Prose copies your draft. Paste it with ⌘V." :
                "The Prose keyboard is optional. It can access the active field and ignores ordinary typing. Switch back in the input menu, or leave it off and paste with ⌘V.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("Finishing setup turns off automatic API edits. Prose never presses Send.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                ProseMark(mode:wizard.listening && !wizard.awaitingInput ? .listening(wizard.meter) : .ready, size:32)
                Text("Prose").font(.system(size:18,weight:.semibold))
                Spacer()
                Text("Step \(wizard.page+1) of 3").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    bodyContent
                    if !wizard.note.isEmpty {
                        HStack {
                            if wizard.working { ProgressView().controlSize(.small) }
                            Text(wizard.note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(2)
            }
            .id(wizard.page)
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                if wizard.page == 2 { wizard.refreshSource() }
            }
            Divider()
            HStack {
                if wizard.page > 0 || wizard.working {
                    Button(wizard.working ? "Cancel download" : "Back") {
                        wizard.cancel()
                        wizard.page = max(0,wizard.page-1)
                    }
                }
                Spacer()
                if wizard.page == 2 && wizard.state.canBegin {
                    Button("Try Prose Pad") { wizard.save(); done(true) }
                }
                Button(wizard.page == 0 && wizard.local && (engine.phase != .ready || wizard.precision != engine.precision) ? "Download & continue" :
                       wizard.page == 2 ? "Finish setup" : "Continue") {
                    switch wizard.page {
                    case 0: wizard.prepare()
                    case 1: wizard.cancel(); wizard.refreshSource(); wizard.page = 2
                    default: wizard.save(); done(false)
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(wizard.working || wizard.listening)
            }.controlSize(.large)
        }
        .font(.system(size:14))
        .padding(.horizontal,34).padding(.top,40).padding(.bottom,26)
        .frame(width:596,height:504,alignment:.topLeading).tint(tint)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            wizard.refreshSource()
        }
    }
}
