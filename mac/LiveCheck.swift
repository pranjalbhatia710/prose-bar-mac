import AppKit
import AVFoundation
import SwiftUI

/// A user-initiated, time-limited check of the actual microphone and IMK path.
/// No account, clipboard or API. Only a fixed TextEdit fixture goes to disk.
@MainActor final class LiveCheck: ObservableObject {
    @Published var modern = false
    @Published var streaming = false
    @Published private(set) var busy = false
    @Published private(set) var report = ""
    private var audio = SpeechInput()
    private let synth = AVSpeechSynthesizer()
    private var run = 0
    private var started = false
    private var levelDetected = false
    private var metrics = DictationMetrics()
    static let sample = "Blue sky over the lake"
    private var fixture:URL?
    func openExample() {
        guard !busy else { return }
        do {
            let example = Data("PROSE CHECK".utf8)
            let file:URL
            if let fixture, (try? Data(contentsOf:fixture)) == example { file = fixture }
            else {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ProseCheck-"+UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                file = dir.appendingPathComponent("Prose Test.txt")
                try example.write(to:file,options:.withoutOverwriting)
                fixture = file
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let application = URL(fileURLWithPath:"/System/Applications/TextEdit.app",isDirectory:true)
            NSWorkspace.shared.open([file],withApplicationAt:application,configuration:config) { [weak self] _, error in
                DispatchQueue.main.async {
                    self?.report = error == nil ? "Click after CHECK in TextEdit, then test insertion." : "Could not open TextEdit."
                }
            }
        } catch { report = "Could not prepare a temporary test page." }
    }
    private func ticket() -> (Insertion?,String) {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.TextEdit" else {
            return (nil,"Bring the TextEdit test document to the front.")
        }
        guard let editor = ProseInputController.front else {
            return (nil,"No TextEdit input session. Select Prose Bar, then type in the document.")
        }
        let target = Insertion(editor,accept: { $0.content == "PROSE CHECK" && $0.caret == 11 })
        if let target { return (target,"TextEdit ready.") }
        return (nil,editor.reason ?? "Use only PROSE CHECK with the cursor at the end.")
    }
    private func commit(_ target:Insertion, _ phrase:String) -> String {
        switch target.commit(" " + phrase,stillCurrent:{ true }) {
        case .inserted: return "TextEdit insertion verified."
        case .unavailable: return "Destination changed. Nothing inserted."
        case .uncertain: return "Insertion unconfirmed. Check the test document."
        }
    }
    func insert() {
        guard !busy else { return }
        let (destination,note) = ticket()
        guard let destination else { report = note; return }
        report = commit(destination,Self.sample)
    }
    func cancel() {
        run += 1
        if synth.isSpeaking { synth.stopSpeaking(at:.immediate) }
        audio.cancel()
        busy = false
        report = ""
    }
    func listen(playSample:Bool) {
        guard !busy else { return }
        cancel()
        let tag = run
        busy = true
        started = false
        levelDetected = false
        report = streaming ? "Starting local streaming recognition…" : "Allow speech recognition and microphone access when prompted."
        metrics.begin()
        let (target,note) = ticket()
        audio.start(modern:modern,streaming:streaming,partial:{ [weak self] _ in
            guard let self, self.run == tag else { return }
            self.metrics.partial()
        },level:{ [weak self] level in
            guard let self, self.run == tag else { return }
            if level > 0.03 { self.levelDetected = true }
            guard !self.started else { return }
            self.started = true
            self.report = "Microphone active · listening for “Blue sky over the lake”"
            let speech = AVSpeechUtterance(string:Self.sample)
            speech.voice = AVSpeechSynthesisVoice(language:"en-US")
            if playSample { self.synth.speak(speech) }
            DispatchQueue.main.asyncAfter(deadline:.now()+4.5) { [weak self] in
                guard let self, self.run == tag, self.busy else { return }
                self.metrics.stop()
                self.audio.finish()
            }
        },completion:{ [weak self] words, issue in
            guard let self, self.run == tag else { return }
            let signal = self.levelDetected ? "Mic signal detected." : self.started ? "No clear mic signal." : "Mic did not start."
            let match = DictationMetrics.wordErrorRate(reference:Self.sample,transcript:words) == 0
            self.cancel()
            if let issue { self.report = signal + " " + issue; return }
            self.metrics.final()
            guard match else { self.report = signal + " Phrase mismatch. Nothing inserted."; return }
            let result = target.map { self.commit($0,Self.sample) } ?? note
            self.report = "Mic matched all five words. " + result + "\n" + self.metrics.summary
        })
        DispatchQueue.main.asyncAfter(deadline:.now()+55) { [weak self] in
            guard let self, self.run == tag, self.busy else { return }
            self.cancel()
            self.report = "Check timed out. You can try again."
        }
    }
}

struct LiveCheckView:View {
    @ObservedObject var check: LiveCheck
    let close: () -> Void
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Test on this Mac").font(.headline)
                Spacer()
                Button("Open test page"){ check.openExample() }.buttonStyle(ActionStyle()).disabled(check.busy)
            }
            Text("Leave the cursor after PROSE CHECK in TextEdit. Test insertion adds a phrase. Undo with ⌘Z before testing again.").font(.callout)
            Text("Say “Blue sky over the lake” or play it through the speakers. The mic listens for five seconds. Only a match can be inserted. No API or clipboard.").font(.callout).foregroundStyle(.secondary)
            if check.streaming {
                Text("Parakeet · local streaming").font(.caption)
            } else if #available(macOS 26.0,*) {
                Toggle("Test SpeechAnalyzer instead of standard dictation",isOn:$check.modern)
                    .toggleStyle(.checkbox).disabled(check.busy).font(.caption)
            }
            Text(check.report).font(.system(size:12,weight:.medium)).foregroundStyle(Color.white)
                .frame(height:64,alignment:.topLeading)
            HStack {
                Button("Test insertion"){ check.insert() }.buttonStyle(ActionStyle()).disabled(check.busy)
                Button("Speak"){ check.listen(playSample:false) }.buttonStyle(ActionStyle(color:Color(red:0.69,green:0.94,blue:0.78))).disabled(check.busy)
                Button("Play"){ check.listen(playSample:true) }.buttonStyle(ActionStyle()).disabled(check.busy)
                Spacer()
                Button(check.busy ? "Stop" : "Done") { close() }.buttonStyle(ActionStyle())
            }
        }.frame(width:358,alignment:.leading).padding(8)
    }
}
