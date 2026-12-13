import AppKit
import InputMethodKit
import Carbon.HIToolbox
import CryptoKit
import ClientBoundary

// Use explicit zero-length ranges only. Never replace "whatever is selected"
// or use NSNotFound as an insertion position, even after a successful preflight.
struct EditorSnapshot {
    let identity: String
    let content: String
    let selection: NSRange

    var caret: Int? {
        guard !identity.isEmpty, selection.length == 0, selection.location != NSNotFound,
              content.utf16.count <= 12000, Range(selection,in:content) != nil else { return nil }
        return selection.location
    }
}

enum WriteAttempt { case declined, dispatched, unknown }

protocol ProseEditor: AnyObject {
    @MainActor var label: String { get }
    @MainActor var revision: UInt64 { get }
    @MainActor func snapshot() -> EditorSnapshot?
    @MainActor func snapshot(boundTo identity:String) -> EditorSnapshot?
    // Check approval synchronously after the final host query, before insertText.
    @MainActor func put(_ words:String, matching expected:EditorSnapshot, revision stamp:UInt64,
                        stillCurrent: @escaping () -> Bool) -> WriteAttempt
}

extension ProseEditor {
    // Native editors already retain one specific text view. An external input
    // session overrides this requirement to check the token before any text read.
    @MainActor func snapshot(boundTo identity:String) -> EditorSnapshot? {
        guard let state = snapshot(), state.identity.utf8.elementsEqual(identity.utf8) else { return nil }
        return state
    }
}

// A geometry request belongs to one captured ticket. Never retarget it to
// whichever text field happens to be active during layout.
private struct CaretRequest {
    let identity: String
    let range: NSRange
    let revision: UInt64
    let hash: SHA256.Digest

    func matches(_ state: EditorSnapshot?) -> Bool {
        guard let state, state.identity.utf8.elementsEqual(identity.utf8),
              state.caret == range.location else { return false }
        return SHA256.hash(data: Data(state.content.utf8)) == hash
    }

    // Zero-width insertion points are normal. A whole line is not a caret.
    // The panel chooses a screen and checks its visible frame separately.
    static func usable(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite &&
        (0...4).contains(rect.size.width) && rect.size.height > 0 && rect.size.height <= 256
    }
}

private protocol CaretGeometry: ProseEditor {
    @MainActor func caretRect(_ request: CaretRequest) -> NSRect?
    @MainActor func inkRects(_ request: CaretRequest, ranges: [NSRange]) -> [NSRect]?
}

@MainActor final class Insertion {
    enum Outcome { case inserted, unavailable, uncertain }
    private weak var editor: ProseEditor?
    private let caret: Int
    private let identity: String
    private let hash: SHA256.Digest
    private let revision: UInt64
    private let expiry = ProcessInfo.processInfo.systemUptime + 100
    let label: String
    let atEnd: Bool
    var emptyField: Bool { atEnd && caret == 0 }
    private var receipt: CaretRequest?
    private var consumed = false
    init?(_ editor:ProseEditor, accept:(EditorSnapshot)->Bool = { _ in true }) {
        let version = editor.revision
        guard let state = editor.snapshot(), let offset = state.caret, accept(state),
              version == editor.revision else { return nil }
        self.editor = editor
        identity = state.identity
        revision = version
        caret = offset
        atEnd = offset == state.content.utf16.count
        label = editor.label
        hash = SHA256.hash(data:Data(state.content.utf8))
    }

    // A Prose Pad editor can never stay key when the review panel takes focus.
    var availableDuringReview: Bool {
        guard !consumed, let editor, !(editor is NativeEditor) else { return false }
        return editor.revision == revision && ProcessInfo.processInfo.systemUptime < expiry
    }

    // A cheap cache check only. A client can change fields without advancing
    // the revision, so this never authorizes a write or a fresh measurement.
    var hasCurrentAnchor: Bool {
        !consumed && editor?.revision == revision && ProcessInfo.processInfo.systemUptime < expiry
    }

    func validatedCaretRect() -> NSRect? {
        guard hasCurrentAnchor, let source = editor as? CaretGeometry else { return nil }
        let request = CaretRequest(identity: identity, range: NSRange(location: caret, length: 0),
                                   revision: revision, hash: hash)
        guard let rect = source.caretRect(request), hasCurrentAnchor,
              CaretRequest.usable(rect) else { return nil }
        return rect
    }

    // The receipt can only measure a completed write. It can never issue one.
    // Ask the destination for exact word bounds, including shaping and kerning.
    // A wrap, a moved caret or an approximate rectangle loses the flourish.
    func inkRects(_ spans: [NSRange]) -> [NSRect]? {
        guard let ticket = receipt, let source = editor as? CaretGeometry,
              source.revision == ticket.revision, spans.count <= 3 else { return nil }
        let n = ticket.range.location - caret
        var ranges = [NSRange(location:caret, length:n)]
        for span in spans {
            guard (0...n).contains(span.location), (0...(n-span.location)).contains(span.length) else { return nil }
            ranges.append(NSRange(location: caret + span.location, length: span.length))
        }
        guard let bounds = source.inkRects(ticket, ranges:ranges),
              bounds.count == ranges.count, source.revision == ticket.revision else { return nil }
        return bounds
    }
    var receiptCurrent: Bool {
        guard let receipt else { return false }
        return editor?.revision == receipt.revision
    }

    func commit(_ words:String, stillCurrent: @escaping () -> Bool) -> Outcome {
        guard !consumed else { return .uncertain }
        consumed = true
        guard !words.isEmpty, let editor, editor.revision == revision,
              ProcessInfo.processInfo.systemUptime < expiry,
              let now = editor.snapshot(boundTo:identity), now.caret == caret,
              SHA256.hash(data:Data(now.content.utf8)) == hash,
              now.content.utf16.count + words.utf16.count <= 12000,
              let range = Range(now.selection, in:now.content),
              stillCurrent(), editor.revision == revision else { return .unavailable }
        let expected = now.content.replacingCharacters(in:range,with:words)
        // After dispatch, even a timeout can mean the write succeeded. Never
        // auto-copy or try another target if we cannot read back this result.
        switch editor.put(words, matching:now, revision:revision, stillCurrent:{
            stillCurrent() && ProcessInfo.processInfo.systemUptime < self.expiry
        }) {
        case .declined: return .unavailable
        case .unknown: return .uncertain
        case .dispatched: break
        }
        guard let after = editor.snapshot(boundTo:identity), after.content.utf8.elementsEqual(expected.utf8)
        else { return .uncertain }
        if atEnd, let end = after.caret, end == expected.utf16.count, words.utf8.count <= 512 {
            receipt = CaretRequest(identity:identity, range:after.selection, revision:editor.revision,
                                   hash:SHA256.hash(data:Data(expected.utf8)))
        }
        return .inserted
    }
}

// Only Apple's input service can supply an external client. We don't query
// Accessibility, inspect another app's pasteboard or post keyboard events.
@objc(ProseInputController)
final class ProseInputController: IMKInputController {
    private static weak var current: ProseInputController?
    private var session: MacClient?
    static var front: MacClient? { current?.session }

    override func activateServer(_ sender:Any!) {
        super.activateServer(sender)
        guard Thread.isMainThread else { return }
        Self.current?.session?.invalidate()
        Self.current = self
        session = nil
        var input: IMKTextInput?
        guard ProseClientCall({ input = self.client() }), let input else { return }
        session = MacClient(input)
    }
    override func deactivateServer(_ sender:Any!) {
        session?.invalidate()
        session = nil
        if Self.current === self { Self.current = nil }
        super.deactivateServer(sender)
    }
    override func didCommand(by aSelector:Selector!, client sender:Any!) -> Bool {
        session?.advance()
        return false
    }
    override func inputText(_ string:String!, client sender:Any!) -> Bool {
        // Leave all ordinary input to macOS. Never inspect or retain the key.
        session?.advance()
        return false
    }
}

final class MacClient: ProseEditor {
    private static let supportedHosts = [
        "com.apple.TextEdit":"/System/Applications/TextEdit.app",
        "com.apple.mail":"/System/Applications/Mail.app",
        "com.apple.MobileSMS":"/System/Applications/Messages.app",
        "com.apple.Notes":"/System/Applications/Notes.app"
    ]
    private static let optInKey = "ProseInsertionHosts"
    private static var customHosts: [String:String] {
        UserDefaults.standard.dictionary(forKey:optInKey) as? [String:String] ?? [:]
    }
    static func canOptIn(_ bundle:String, path:String) -> Bool {
        guard !bundle.isEmpty, bundle != Bundle.main.bundleIdentifier, !bundle.hasPrefix("com.apple."),
              !bundle.contains("/"), !path.contains("/../"), path.hasSuffix(".app") else { return false }
        let parent = URL(fileURLWithPath:path).deletingLastPathComponent().standardizedFileURL.path
        return parent == "/Applications" || parent == NSHomeDirectory() + "/Applications"
    }
    static func eligible(_ bundle:String, path:String) -> Bool {
        if let expected = supportedHosts[bundle] { return expected == path }
        return canOptIn(bundle,path:path) && customHosts[bundle] == path
    }
    static func toggleOptIn(_ bundle:String, path:String) {
        guard canOptIn(bundle,path:path) else { return }
        var hosts = customHosts
        hosts[bundle] = hosts[bundle] == path ? nil : path
        UserDefaults.standard.set(hosts,forKey:optInKey)
        ProseInputController.front?.advance()
    }
    // The macOS TextEdit IMK bridge reports (NSNotFound, NSNotFound)
    // at a plain caret. Limit this representation to that verified system host.
    // Prose creates no marked text, and another input session ends this ticket.
    static func acceptsMark(_ mark:NSRange, in bundle:String) -> Bool {
        mark.length == 0 || (bundle == "com.apple.TextEdit" && mark.location == NSNotFound && mark.length == NSNotFound)
    }
    private let client: IMKTextInput
    private var valid = true
    private var counter: UInt64 = 0
    var revision: UInt64 { counter }
    private(set) var label = "the original app"
    private let foreground: () -> (String, pid_t, String)?
    private var owner: pid_t?
    private(set) var reason:String?
    init(_ client: IMKTextInput, foreground: @escaping () -> (String, pid_t, String)? = {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let id = app.bundleIdentifier, let path = app.bundleURL?.path,
              MacClient.eligible(id,path:path) else { return nil }
        return (id,app.processIdentifier,app.localizedName ?? id)
    }) {
        self.client = client
        self.foreground = foreground
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector:#selector(applicationChanged),name:NSWorkspace.didActivateApplicationNotification, object:nil)
    }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }
    @objc private func applicationChanged(_ notification:Notification) { advance() }
    func advance() { counter &+= 1 }
    func invalidate() { valid = false; advance() }

    @MainActor func snapshot() -> EditorSnapshot? { snapshot(for: nil) }

    @MainActor func snapshot(boundTo identity:String) -> EditorSnapshot? {
        snapshot(for:nil, boundTo:identity)
    }

    @MainActor private func snapshot(for request: CaretRequest?, boundTo identity:String? = nil) -> EditorSnapshot? {
        reason = "No supported foreground editor."
        guard valid, let (bundle,pid,name) = foreground(),
              Self.supportedHosts[bundle] != nil || Self.customHosts[bundle] != nil,
              owner == nil || owner == pid else { return nil }
        let stamp = revision
        var result:EditorSnapshot?
        let ok = ProseClientCall {
            self.reason = "Input session belongs to a different app."
            guard self.client.bundleIdentifier() == bundle else { return }
            self.reason = "Editor did not grant input method document access."
            guard self.client.supportsProperty(TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)) else { return }
            self.reason = "Finish any marked text first."
            guard Self.acceptsMark(self.client.markedRange(),in:bundle) else { return }
            self.reason = "No stable field identifier."
            guard let token = self.client.uniqueClientIdentifierString(), !token.isEmpty else { return }
            if let identity, !token.utf8.elementsEqual(identity.utf8) {
                self.reason = "The original field is no longer active."
                return
            }
            self.reason = "Editor needs an empty selection and a readable document."
            let range = self.client.selectedRange()
            guard range.location != NSNotFound, range.length == 0 else { return }
            // A geometry callback may have changed fields. Stop before
            // reading any text from the newly focused field.
            if let request {
                guard token.utf8.elementsEqual(request.identity.utf8), range == request.range,
                      self.valid, self.revision == request.revision else { return }
            }
            guard self.valid, self.revision == stamp,
                  self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(token.utf8) == true else { return }
            let count = self.client.length()
            guard (0...12000).contains(count), range.location <= count else { return }
            self.reason = "Could not verify the full document and caret."
            var actual = NSRange(location:NSNotFound,length:0)
            let whole = NSRange(location:0,length:count)
            let value: String
            if count == 0 {
                // Some IMK clients return nil for a zero-length substring.
                guard self.valid, self.revision == stamp,
                      self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(token.utf8) == true,
                      self.client.length() == 0 else { return }
                value = ""
            } else {
                guard self.valid, self.revision == stamp,
                      self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(token.utf8) == true,
                      let read = self.client.string(from:whole,actualRange:&actual),
                      actual == whole, read.utf16.count == count else { return }
                value = read
            }
            self.reason = "Field identity or selection changed during the read."
            guard self.client.selectedRange() == range,
                  self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(token.utf8) == true else { return }
            self.reason = "The editor changed while checking focus."
            result = EditorSnapshot(identity:token, content:value, selection:range)
        }
        guard ok, valid, revision == stamp, let result, foreground()?.1 == pid else { return nil }
        reason = nil
        owner = pid
        label = name
        return result
    }

    @MainActor func put(_ words:String, matching expected:EditorSnapshot, revision stamp:UInt64,
                        stillCurrent: @escaping () -> Bool) -> WriteAttempt {
        guard valid, let owner, let caret = expected.caret, let (bundle,pid,_) = foreground(),
              pid == owner, valid, revision == stamp else { return .declined }
        var didDispatch = false
        let completed = ProseClientCall {
            // The last foreground check can pump callbacks. Recheck the actual
            // client *after* it returns. Opaque identifiers are byte strings.
            let count = expected.content.utf16.count
            guard self.client.bundleIdentifier() == bundle,
                  self.client.supportsProperty(TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)),
                  self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(expected.identity.utf8) == true,
                  self.client.length() == count else { return }
            if count > 0 {
                let whole = NSRange(location:0,length:count)
                var read = NSRange(location:NSNotFound,length:0)
                guard self.valid, self.revision == stamp,
                      self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(expected.identity.utf8) == true,
                      let value = self.client.string(from:whole,actualRange:&read), read == whole,
                      value.utf8.elementsEqual(expected.content.utf8) else { return }
            }
            guard Self.acceptsMark(self.client.markedRange(),in:bundle),
                  self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(expected.identity.utf8) == true,
                  self.client.length() == count,
                  self.client.selectedRange() == expected.selection,
                  self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(expected.identity.utf8) == true,
                  // A reentrant discard can revoke approval without changing the editor.
                  stillCurrent(), self.revision == stamp, self.valid else { return }
            didDispatch = true
            self.client.insertText(words, replacementRange:NSRange(location:caret,length:0))
        }
        guard didDispatch else { return .declined }
        return completed ? .dispatched : .unknown
    }
}

extension MacClient: CaretGeometry {
    @MainActor fileprivate func inkRects(_ request: CaretRequest, ranges: [NSRange]) -> [NSRect]? {
        guard valid, revision == request.revision, request.matches(snapshot(for:request)) else { return nil }
        var results = [NSRect]()
        for range in ranges {
            var actual = NSRange(location:NSNotFound, length:0)
            var rect = NSRect.zero
            guard valid, revision == request.revision, ProseClientCall({
                guard self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(request.identity.utf8) == true,
                      self.client.selectedRange() == request.range else { return }
                rect = self.client.firstRect(forCharacterRange:range, actualRange:&actual)
            }), actual == range else { return nil }
            results.append(rect)
        }
        return request.matches(snapshot(for:request)) && revision == request.revision ? results : nil
    }
    @MainActor fileprivate func caretRect(_ request: CaretRequest) -> NSRect? {
        // snapshot's final foreground query may itself run host callbacks.
        // Check the live field again after it returns, inside the exception guard.
        func stillMatches() -> Bool {
            guard valid, revision == request.revision, let state = snapshot(for: request),
                  request.matches(state), let (bundle, pid, _) = foreground(), pid == owner else { return false }
            var matches = false
            let ok = ProseClientCall {
                matches = self.client.bundleIdentifier() == bundle &&
                    self.client.supportsProperty(TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)) &&
                    Self.acceptsMark(self.client.markedRange(), in: bundle) &&
                    self.client.length() == state.content.utf16.count &&
                    self.client.selectedRange() == request.range &&
                    self.client.uniqueClientIdentifierString()?.utf8.elementsEqual(request.identity.utf8) == true
            }
            return ok && matches && valid && revision == request.revision
        }

        guard stillMatches() else { return nil }
        let missing = NSRange(location: NSNotFound, length: 0)
        var actual = missing
        var rect = NSRect.zero
        guard ProseClientCall({
            rect = self.client.firstRect(forCharacterRange: request.range, actualRange: &actual)
        }), stillMatches() else { return nil }
        if actual == request.range && CaretRequest.usable(rect) { return rect }
        // A reported different range is contradictory evidence. Only try the
        // original UTF-16 offset when the host supplied no usable rectangle.
        guard actual == missing || actual == request.range else { return nil }
        var line = NSRect.zero
        guard ProseClientCall({
            _ = self.client.attributes(forCharacterIndex: request.range.location, lineHeightRectangle: &line)
        }), stillMatches(), CaretRequest.usable(line) else { return nil }
        return line
    }
}

@MainActor final class NativeEditor: NSObject, ProseEditor {
    let label = "Prose Pad"
    private let id = UUID().uuidString
    private weak var field: NSTextView?
    private weak var window: NSWindow?
    private(set) var revision: UInt64 = 0
    init(_ view:NSTextView) {
        field = view
        window = view.window
        super.init()
        for name in [NSTextView.didChangeSelectionNotification,NSTextView.didChangeTypingAttributesNotification,
                     NSText.didChangeNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(changed),name:name,object:view)
        }
        if let window {
            for name in [NSWindow.willCloseNotification,NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self,selector:#selector(changed),name:name,object:window)
            }
        }
    }
    @objc func changed() { revision &+= 1 }
    func snapshot() -> EditorSnapshot? {
        guard let field, let window, window.isKeyWindow, window.isVisible,
              window.firstResponder === field, field.window === window, field.isEditable,
              !field.isFieldEditor, !field.hasMarkedText(), field.selectedRanges.count == 1,
              field.string.utf16.count <= 12000 else { return nil }
        return EditorSnapshot(identity:id, content:field.string, selection:field.selectedRange())
    }
    func put(_ words:String, matching expected:EditorSnapshot, revision stamp:UInt64,
             stillCurrent: @escaping () -> Bool) -> WriteAttempt {
        guard let field, let now = snapshot(), now.caret != nil,
              now.identity.utf8.elementsEqual(expected.identity.utf8),
              now.selection == expected.selection, now.content.utf8.elementsEqual(expected.content.utf8),
              stillCurrent(), revision == stamp else { return .declined }
        return ProseClientCall { field.insertText(words,replacementRange:expected.selection) } ? .dispatched : .unknown
    }
}

extension NativeEditor: CaretGeometry {
    fileprivate func inkRects(_ request: CaretRequest, ranges: [NSRange]) -> [NSRect]? {
        guard let field, revision == request.revision, request.matches(snapshot()) else { return nil }
        var results = [NSRect]()
        for range in ranges {
            var actual = NSRange(location:NSNotFound, length:0)
            var rect = NSRect.zero
            guard ProseClientCall({
                rect = field.firstRect(forCharacterRange:range, actualRange:&actual)
            }), actual == range, revision == request.revision else { return nil }
            results.append(rect)
        }
        return request.matches(snapshot()) && revision == request.revision ? results : nil
    }
    fileprivate func caretRect(_ request: CaretRequest) -> NSRect? {
        guard let field, revision == request.revision, request.matches(snapshot()) else { return nil }
        var actual = NSRange(location: NSNotFound, length: 0)
        var rect = NSRect.zero
        guard ProseClientCall({
            rect = field.firstRect(forCharacterRange: request.range, actualRange: &actual)
        }), actual == request.range, request.matches(snapshot()), revision == request.revision else { return nil }
        return rect
    }
}

// A local, undoable writing surface that needs no keyboard installation.
@MainActor final class ProsePad {
    static let shared = ProsePad()
    private var window: NSWindow?
    private(set) var editor: NativeEditor?
    func show() {
        if window == nil {
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:590,height:380),
                               styleMask:[.titled,.closable,.resizable,.miniaturizable], backing:.buffered,defer:false)
            win.title = "Prose Pad  ·  ⌥⇧Space to dictate"
            win.isReleasedWhenClosed = false
            let scroll = NSScrollView(frame:win.contentView!.bounds)
            scroll.hasVerticalScroller = true
            scroll.autoresizingMask = [.width,.height]
            let text = NSTextView(frame:scroll.contentView.bounds)
            text.isRichText = false
            text.allowsUndo = true
            text.font = .systemFont(ofSize:18)
            text.textContainerInset = NSSize(width:24,height:24)
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.setAccessibilityLabel("Prose Pad, temporary writing space")
            scroll.documentView = text
            win.contentView = scroll
            win.initialFirstResponder = text
            win.center()
            window = win
            editor = NativeEditor(text)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
    static func capture() -> Insertion? {
        if let editor = shared.editor, let ticket = Insertion(editor) { return ticket }
        if let external = ProseInputController.front { return Insertion(external) }
        return nil
    }
}
