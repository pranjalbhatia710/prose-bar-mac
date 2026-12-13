import AppKit
import Carbon.HIToolbox
import InputMethodKit

// Run after finishLaunching(). These text views never attach to a window or
// an input server. Only the IMK adapter and foreground process are simulated.
@MainActor enum InputClientCheck {
    private static let caret = NSRange(location: 0, length: 0)
    private static let sun = NSRange(location: 4, length: 3)

    static func run() {
        DirectAdversary.run()
        checkCaretGeometry()
        let none = NSRange(location:NSNotFound,length:NSNotFound)
        check(MacClient.acceptsMark(none,in:"com.apple.TextEdit"),"TextEdit empty marker")
        check(!MacClient.acceptsMark(none,in:"com.apple.mail"),"unknown mark on Mail")
        check(!MacClient.acceptsMark(NSRange(location:0,length:1),in:"com.apple.TextEdit"),"real mark")
        check(!MacClient.acceptsMark(NSRange(location:NSNotFound,length:1),in:"com.apple.TextEdit"),"incomplete mark")
        print("PASS  Only TextEdit supports the double missing range. Real marked text remains blocked.")
        let unknown = InputAdapter()
        unknown.bundle = "test.prose.reuses-fields"
        unknown.ignoreRange = true
        check(Insertion(unknown.client()) == nil && unknown.reads == 0 && unknown.writes.isEmpty,
              "unverified host entered the direct path")
        check(!MacClient.eligible("com.apple.TextEdit",path:"/Applications/another.app"),
              "wrong bundle path accepted")
        check(!MacClient.canOptIn("com.apple.TextEdit",path:"/Applications/TextEdit.app") &&
              !MacClient.canOptIn("org.example.writer",path:"/tmp/Writer.app") &&
              MacClient.canOptIn("org.example.writer",path:"/Applications/Writer.app"),
              "custom host opt-in bypassed the protected path policy")
        print("PASS  Unknown host and lookalike app refused before reading a document.")
        exercise("") { input, _, ticket in
            check(ticket.commit("BLUE", stillCurrent: { true }) == .inserted &&
                  input.field.string == "BLUE" && input.writes == [caret], "empty field")
        }
        exercise { input, _, ticket in
            check(ticket.commit("BLUE", stillCurrent: { true }) == .inserted, "ordinary insertion")
            check(input.field.string == "BLUERED SUN" && input.writes == [caret], "wrong insertion range")
            check(ticket.commit("BLUE", stillCurrent: { true }) != .inserted && input.writes.count == 1,
                  "ticket reused")
        }
        exercise("🟦 SUN", at: 2) { input, _, ticket in
            check(ticket.commit("BLUE", stillCurrent: { true }) == .inserted, "UTF-16 caret")
            check(input.field.string == "🟦BLUE SUN" && input.writes == [NSRange(location: 2, length: 0)],
                  "non-BMP offset")
        }
        print("PASS  IMK adapter and NSTextView inserted once at explicit UTF-16 offsets.")

        let unsupported = InputAdapter()
        unsupported.documentAccess = false
        check(Insertion(unsupported.client()) == nil && unsupported.reads == 0 && unsupported.writes.isEmpty,
              "client without document access exposed text")
        let selected = InputAdapter()
        selected.field.setSelectedRange(sun)
        check(Insertion(selected.client()) == nil && selected.reads == 0, "nonempty selection accepted")
        let marked = InputAdapter()
        marked.composing = true
        check(Insertion(marked.client()) == nil && marked.reads == 0, "composition accepted")
        refuse("cursor moved") { input, _ in input.field.setSelectedRange(NSRange(location: 4, length: 0)) }
        refuse("selection appeared") { input, _ in input.field.setSelectedRange(sun) }
        refuse("same-length edit") { input, _ in
            input.field.string = "RED SKY"
            input.field.setSelectedRange(caret)
        }
        refuse("different process") { input, _ in input.pid += 1 }
        refuse("foreground unavailable") { input, _ in input.foreground = false }
        refuse("different client") { input, _ in input.token = "other" }
        refuse("missing token") { input, _ in input.token = "" }
        refuse("document access lost") { input, _ in input.documentAccess = false }
        refuse("partial read") { input, _ in input.reportPartialRange = true }
        refuse("session invalidated") { _, client in client.invalidate() }
        exercise { input, _, ticket in
            let result = ticket.commit("BLUE", stillCurrent: { false })
            check(result == .unavailable && input.writes.isEmpty, "review changed")
        }
        exercise { input, client, ticket in
            let result = ticket.commit("BLUE") { client.advance(); return true }
            check(result == .unavailable && input.writes.isEmpty, "revision advanced during preflight")
        }
        print("PASS  Unsupported clients, changed targets, stale text and stale carets stopped before dispatch.")

        exercise { input, _, ticket in
            // At this point MacClient.put has already chosen the range.
            input.onDispatch = { $0.field.setSelectedRange(sun) }
            let result = ticket.commit("BLUE", stillCurrent: { true })
            check(input.selectionAtDispatch == sun && input.writes == [caret], "race was not exercised")
            check(input.field.string == "BLUERED SUN", "a late selection redirected a ranged write")
            check(result == .inserted || result == .uncertain, "dispatched write reported unavailable")
            print("PASS  Selection moved to SUN inside insertText. Explicit range preserved SUN.", result)
        }
        exercise { input, _, ticket in
            input.reject = true
            uncertain(input, ticket, expected: "RED SUN", reason: "silent rejection")
        }
        exercise { input, _, ticket in
            input.onDispatch = { $0.foreground = false }
            uncertain(input, ticket, expected: "BLUERED SUN", reason: "lost foreground after dispatch")
        }
        print("PASS  Rejection and unavailable readback stayed uncertain without a second write.")

        // Bypass process verification with a fixture masquerading as an Apple
        // editor. Negative controls deliberately violate the host contract.
        // Readback can detect an unexpected result but cannot roll it back.
        exercise { input, _, ticket in
            input.onDispatch = { $0.field.setSelectedRange(sun) }
            input.ignoreRange = true
            uncertain(input, ticket, expected: "RED BLUE", reason: "host ignored explicit range")
            print("LIMIT  A simulated client ignoring the range replaced SUN. Readback detected the damage.")
        }
        exercise { input, _, ticket in
            let first = input.field
            input.onDispatch = { $0.field = InputAdapter.makeField("RED SUN", at: 0) }
            let result = ticket.commit("BLUE", stillCurrent: { true })
            check(input.writes == [caret] && first.string == "RED SUN" && input.field.string == "BLUERED SUN",
                  "same-token field swap control")
            print("LIMIT  Simulated client reused its token across identical fields. Second field changed.", result)
        }
    }

    private static func checkCaretGeometry() {
        let point = NSRect(x: -340, y: 215, width: 0, height: 17)
        let fallback = NSRect(x: 80, y: -45, width: 2, height: 19)
        exercise("🟦 SUN", at: 2) { input, client, ticket in
            check(!ticket.atEnd, "overlay would obscure existing text")
            input.first = point
            input.line = fallback
            check(ticket.validatedCaretRect() == point &&
                  input.rectQueries == [NSRange(location: 2, length: 0)] && input.lineQueries.isEmpty,
                  "exact UTF-16 caret should win over line rectangle")
            let reads = input.reads, calls = input.foregroundChecks
            check(ticket.hasCurrentAnchor && ticket.hasCurrentAnchor &&
                  input.reads == reads && input.foregroundChecks == calls && input.rectQueries.count == 1,
                  "cache check queried the client")
            client.advance()
            check(!ticket.hasCurrentAnchor && ticket.validatedCaretRect() == nil &&
                  input.rectQueries.count == 1 && input.reads == reads && input.writes.isEmpty,
                  "stale revision still anchored")
        }
        exercise("") { input, _, ticket in
            input.first = point
            check(ticket.atEnd && ticket.emptyField && ticket.inkRects([]) == nil, "premature receipt")
            check(ticket.validatedCaretRect() == point, "empty document caret")
            check(ticket.commit("BLUE", stillCurrent: { true }) == .inserted &&
                  !ticket.hasCurrentAnchor && ticket.validatedCaretRect() == nil &&
                  input.writes == [caret], "measurement consumed or reused an insertion")
        }
        exercise("") { input, client, ticket in
            let edit = NSRange(location:2,length:2)
            input.first = NSRect(x:30,y:70,width:19,height:17)
            check(ticket.commit("BLUE",stillCurrent:{true}) == .inserted, "receipt setup")
            check(ticket.inkRects([edit])?.count == 2 &&
                  input.rectQueries == [NSRange(location:0,length:4), edit], "wrong receipt queries")
            input.actual = NSRange(location:0,length:1)
            check(ticket.inkRects([edit]) == nil,"partial receipt accepted")
            input.actual = nil
            input.onRect = { value in value.field.setSelectedRange(NSRange(location:0,length:1)) }
            check(ticket.inkRects([edit]) == nil && input.writes == [caret],"receipt retargeted a selection")
            client.advance()
            check(!ticket.receiptCurrent && ticket.inkRects([]) == nil,"receipt outlived its field")
        }
        exercise("🟦 SUN", at: 2) { input, _, ticket in
            input.line = fallback
            check(ticket.validatedCaretRect() == fallback && input.lineQueries == [2] &&
                  input.writes.isEmpty, "line fallback changed offset")
        }
        exercise { input, _, ticket in
            input.first = point
            input.actual = sun
            input.line = fallback
            check(ticket.validatedCaretRect() == nil && input.lineQueries.isEmpty,
                  "contradictory range fell back")
        }
        for rect in [NSRect.zero, NSRect(x: 0, y: 0, width: 300, height: 18),
                     NSRect(x: CGFloat.nan, y: 0, width: 1, height: 20),
                     NSRect(x: 5, y: 6, width: 1, height: CGFloat.infinity)] {
            exercise { input, _, ticket in
                input.first = rect
                input.line = rect
                check(ticket.validatedCaretRect() == nil && input.writes.isEmpty,
                      "invalid or full-line geometry accepted")
                check(ticket.commit("BLUE", stillCurrent: { true }) == .inserted,
                      "missing geometry changed insertion behavior")
            }
        }
        exercise { input, _, ticket in
            input.first = point
            input.line = fallback
            let reads = input.reads
            input.onRect = {
                $0.field = InputAdapter.makeField("RED SUN", at: 0)
                $0.token = "second"
            }
            check(ticket.validatedCaretRect() == nil && input.rectQueries == [caret] &&
                  input.reads == reads + 1 && input.lineQueries.isEmpty && input.writes.isEmpty,
                  "geometry queried the replacement field after a field switch")
        }
        exercise { input, _, ticket in
            input.first = point
            input.onRect = { $0.field.string = "RED SKY"; $0.field.setSelectedRange(caret) }
            check(ticket.validatedCaretRect() == nil && input.writes.isEmpty,
                  "same-length edit during firstRect")
        }
        exercise { input, _, ticket in
            input.first = point
            input.onRect = { $0.pid += 1 }
            check(ticket.validatedCaretRect() == nil && input.writes.isEmpty, "foreground switched during firstRect")
        }
        exercise { input, _, ticket in
            input.line = fallback
            input.onLine = { $0.field.setSelectedRange(sun) }
            check(ticket.validatedCaretRect() == nil && input.lineQueries == [0] && input.writes.isEmpty,
                  "selection appeared during line fallback")
        }
        print("PASS  Synthetic caret rectangles used the saved UTF-16 offset and rejected stale fields and ambiguous geometry.")
    }

    private static func exercise(_ text: String = "RED SUN", at offset: Int = 0,
                                 _ body: (InputAdapter, MacClient, Insertion) -> Void) {
        let input = InputAdapter(text, at: offset)
        let client = input.client()
        guard let ticket = Insertion(client) else { fail("failed to capture a supported caret") }
        // Insertion intentionally borrows the editor weakly.
        withExtendedLifetime(client) { body(input, client, ticket) }
    }

    private static func refuse(_ reason: String, _ change: (InputAdapter, MacClient) -> Void) {
        exercise { input, client, ticket in
            change(input, client)
            let text = input.field.string, selection = input.field.selectedRange()
            input.first = NSRect(x: 120, y: 180, width: 1, height: 17)
            check(ticket.validatedCaretRect() == nil && input.rectQueries.isEmpty && input.lineQueries.isEmpty,
                  "queried stale geometry after " + reason)
            let result = ticket.commit("BLUE", stillCurrent: { true })
            check(result == .unavailable && input.writes.isEmpty &&
                  input.field.string == text && input.field.selectedRange() == selection, reason)
        }
    }

    private static func uncertain(_ input: InputAdapter, _ ticket: Insertion, expected: String, reason: String) {
        check(ticket.commit("BLUE", stillCurrent: { true }) == .uncertain, reason)
        check(ticket.commit("BLUE", stillCurrent: { true }) != .inserted &&
              input.writes == [caret] && input.field.string == expected, reason + " or duplicate dispatch")
    }

    private static func check(_ condition: Bool, _ reason: String) {
        if !condition { fail(reason) }
    }

    private static func fail(_ reason: String) -> Never {
        print("FAIL  Input client check —", reason)
        exit(1)
    }
}

@MainActor private final class InputAdapter: NSObject, @preconcurrency IMKTextInput {
    var field: NSTextView
    var pid: pid_t = 271
    var foreground = true
    var token = "fixture"
    var bundle = "com.apple.TextEdit"
    var documentAccess = true
    var composing = false
    var reportPartialRange = false
    var reject = false
    var ignoreRange = false
    var onDispatch: ((InputAdapter) -> Void)?
    var first = NSRect.zero
    var line = NSRect.zero
    var actual: NSRange?
    var onRect: ((InputAdapter) -> Void)?
    var onLine: ((InputAdapter) -> Void)?
    private(set) var foregroundChecks = 0
    private(set) var rectQueries: [NSRange] = []
    private(set) var lineQueries: [Int] = []
    private(set) var selectionAtDispatch: NSRange?
    private(set) var writes: [NSRange] = []
    private(set) var reads = 0

    init(_ text: String = "RED SUN", at offset: Int = 0) {
        field = Self.makeField(text, at: offset)
        super.init()
    }

    static func makeField(_ text: String, at offset: Int) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
        view.isRichText = false
        view.string = text
        view.setSelectedRange(NSRange(location: offset, length: 0))
        return view
    }

    func client() -> MacClient {
        MacClient(self) {
            self.foregroundChecks += 1
            return self.foreground ? (self.bundle, self.pid, "Test Editor") : nil
        }
    }

    func bundleIdentifier() -> String? { bundle }
    func uniqueClientIdentifierString() -> String? { token }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool {
        documentAccess && property == TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)
    }
    func selectedRange() -> NSRange { field.selectedRange() }
    func markedRange() -> NSRange { composing ? NSRange(location: 0, length: 1) : field.markedRange() }
    func length() -> Int { field.string.utf16.count }
    func string(from range: NSRange, actualRange: NSRangePointer?) -> String? {
        reads += 1
        guard let region = Range(range, in: field.string) else { return nil }
        actualRange?.pointee = reportPartialRange ? NSRange(location: 0, length: 1) : range
        return String(field.string[region])
    }
    func insertText(_ string: Any?, replacementRange: NSRange) {
        writes.append(replacementRange)
        onDispatch?(self)
        selectionAtDispatch = field.selectedRange()
        guard !reject, let text = string as? String else { return }
        field.insertText(text, replacementRange: ignoreRange ? field.selectedRange() : replacementRange)
    }

    // Synthetic geometry only. Never query actual screen coordinates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        rectQueries.append(range)
        actualRange?.pointee = actual ?? range
        onRect?(self)
        return first
    }
    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle: UnsafeMutablePointer<NSRect>?) -> [AnyHashable: Any]? {
        lineQueries.append(index)
        lineHeightRectangle?.pointee = line
        onLine?(self)
        return nil
    }

    // Unused IMKTextInput requirements.
    func setMarkedText(_ string: Any?, selectionRange: NSRange, replacementRange: NSRange) {
        preconditionFailure("unexpected marked-text write")
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>?) -> Int { NSNotFound }
    func validAttributesForMarkedText() -> [Any]? { [] }
    func overrideKeyboard(withKeyboardNamed name: String?) { preconditionFailure("unexpected keyboard override") }
    func selectMode(_ identifier: String?) { preconditionFailure("unexpected input mode change") }
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { 0 }
}
