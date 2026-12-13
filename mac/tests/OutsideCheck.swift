import AppKit
import Carbon.HIToolbox
import Darwin
import InputMethodKit

// Test-only IMKTextInput witness. Each document query goes to the separate
// AppKit editor. The foreground, host, ticket and dispatch checks in Insertion.swift
// are unmodified. The transport, field identifiers and TSM support are fixtures.
@MainActor private final class OutsideInput: NSObject, @preconcurrency IMKTextInput {
    let host: Session
    var afterRead: Request?
    var switchAfterSelection = false
    var switchOnDelivery = false
    private(set) var dispatches = 0

    init(_ host: Session) {
        self.host = host
        super.init()
    }

    func bundleIdentifier() -> String? { host.exchange(.metadata)?.bundle }
    func uniqueClientIdentifierString() -> String? {
        guard let state = host.exchange(.metadata), let i = state.focused else { return nil }
        return "fixture-window-\(state.windowNumbers[i])"
    }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool {
        property == TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)
    }
    func selectedRange() -> NSRange {
        let saved = host.exchange(.metadata)?.selection ?? NSRange(location: NSNotFound, length: 0)
        if switchAfterSelection {
            switchAfterSelection = false
            _ = host.exchange(.focusSecond)
        }
        return saved
    }
    func markedRange() -> NSRange {
        host.exchange(.metadata)?.mark ?? NSRange(location: 0, length: 1)
    }
    func length() -> Int {
        host.exchange(.length)?.count ?? -1
    }
    func string(from range: NSRange, actualRange: NSRangePointer?) -> String? {
        guard let value = host.exchange(.substring(range))?.fragment else { return nil }
        if let afterRead {
            self.afterRead = nil
            guard host.exchange(afterRead) != nil else { return nil }
        }
        actualRange?.pointee = range
        return value
    }
    func insertText(_ string: Any?, replacementRange: NSRange) {
        dispatches += 1
        guard let word = string as? String else { return }
        _ = host.exchange(.insert(word, replacementRange, switchOnDelivery: switchOnDelivery))
    }

    // Outside the scope of a direct unmarked write.
    func setMarkedText(_ string: Any?, selectionRange: NSRange, replacementRange: NSRange) {
        preconditionFailure("Unexpected marked-text write")
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>?) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle: UnsafeMutablePointer<NSRect>?) -> [AnyHashable: Any]? { nil }
    func validAttributesForMarkedText() -> [Any]? { [] }
    func overrideKeyboard(withKeyboardNamed name: String?) { preconditionFailure("Unexpected keyboard override") }
    func selectMode(_ identifier: String?) { preconditionFailure("Unexpected mode change") }
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
}

@main @MainActor private enum OutsideCheck {
    private static let originals = [Sample.initial, Sample.initial]
    private static let inserted = "🟦BLUE SUN"

    private static func checkReads(_ state: Observation) throws {
        try require(state.reads.contains(0) && state.lengths.contains(0), "Missing baseline document read")
        try require(!state.reads.contains(1) && !state.lengths.contains(1),
                    "Requested replacement-window text or length")
    }

    private static func exercise(_ host: Session, _ body: (OutsideInput, Insertion) throws -> Void) throws {
        let start = try host.inspect(.reset)
        try require(start.documents == originals && start.focused == 0 &&
                    start.selection == Sample.caret && start.writes.isEmpty, "Invalid starting window or caret")
        let transport = OutsideInput(host)
        let editor = MacClient(transport)
        guard let ticket = Insertion(editor, accept: {
            $0.content == Sample.initial && $0.selection == Sample.caret
        }) else { throw CheckFailure("Capture failed. " + (editor.reason ?? "No stable ticket.")) }
        try withExtendedLifetime(editor) { try body(transport, ticket) }
        try require(!host.failed, "Transport failure during test")
    }

    static func main() {
        guard CommandLine.arguments.count == 3 else { exit(2) }
        alarm(40)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        do {
            try run(app: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true),
                    stage: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        } catch let failure as CheckFailure {
            print("FAIL  Outside editor —", failure.message)
            exit(1)
        } catch {
            print("FAIL  Outside editor setup —", type(of: error))
            exit(1)
        }
    }

    private static func run(app: URL, stage: URL) throws {
        print("SCOPE  Real AppKit processes and foreground checks. Test transport, no system IMK/TIS session.")
        let host = try Session(app: app, in: stage)
        defer { host.close() }
        try host.start()

        let calls = host.calls
        let unknown = MacClient(OutsideInput(host))
        try require(Insertion(unknown) == nil && host.calls == calls, "Unapproved host queried")
        // Only this process sees the temporary opt-in. Use the production lookup.
        UserDefaults.standard.register(defaults: ["ProseInsertionHosts": [Sample.bundle: app.path]])
        try require(MacClient.eligible(Sample.bundle, path: app.path), "Fixture path ineligible")
        print("PASS  Unapproved host refused before querying the input adapter")

        try exercise(host) { input, ticket in
            try require(ticket.commit(Sample.word, stillCurrent: { true }) == .inserted, "Write unverified")
            let duplicate = ticket.commit(Sample.word, stillCurrent: { true })
            let state = try host.inspect()
            try require(duplicate == .uncertain && input.dispatches == 1 && state.writes == [0] &&
                        state.ranges == [Sample.caret] && state.focused == 0 &&
                        state.documents == [inserted, Sample.initial], "Wrong destination, range or duplicate")
            let undone = try host.inspect(.undo)
            try require(undone.documents == originals && undone.writes == [0], "Native undo failed")
            print("PASS  One write at UTF-16 offset 2 in window 1, window 2 untouched, native undo restored both")
        }

        try exercise(host) { input, ticket in
            let moved = try host.inspect(.focusSecond)
            try require(moved.focused == 1 && moved.selection == Sample.caret &&
                        moved.documents == originals, "Could not reproduce identical-window switch")
            let result = ticket.commit(Sample.word, stillCurrent: { true })
            let state = try host.inspect()
            try require(result == .unavailable && input.dispatches == 0 && state.writes.isEmpty &&
                        state.focused == 1 && state.documents == originals, "Rerouted to second window")
            try checkReads(state)
            print("PASS  Same document and caret, different key window, zero dispatches or replacement reads")
        }

        try exercise(host) { input, ticket in
            // Return the original caret even though another window took focus
            // during selectedRange(). The next length request would target it.
            input.switchAfterSelection = true
            let result = ticket.commit(Sample.word, stillCurrent: { true })
            let state = try host.inspect()
            try require(!input.switchAfterSelection && state.focused == 1 &&
                        state.selection == Sample.caret && state.documents == originals &&
                        result == .unavailable && input.dispatches == 0 && state.writes.isEmpty,
                        "Did not refuse the window switch during the selection query")
            try checkReads(state)
            print("PASS  Key window changed inside selectedRange, zero dispatches or replacement reads")
        }

        for switchWindow in [false, true] {
            try exercise(host) { input, ticket in
                var armed = false
                let result = ticket.commit(Sample.word) {
                    if !armed {
                        armed = true
                        input.afterRead = switchWindow ? .focusSecond : .selectSun
                    }
                    return true
                }
                let state = try host.inspect()
                let change = switchWindow ? "Identical window took focus" : "Selection appeared"
                try require(armed && input.afterRead == nil &&
                            state.selection == (switchWindow ? Sample.caret : Sample.sun) &&
                            state.focused == (switchWindow ? 1 : 0) && result == .unavailable &&
                            input.dispatches == 0 && state.writes.isEmpty && state.documents == originals,
                            change + " during final read, expected zero dispatches")
                try checkReads(state)
                print("PASS ", change, "during final read, zero dispatches or replacement reads")
            }
        }

        try exercise(host) { input, ticket in
            // Deliberately violate stable routing AFTER the last preflight.
            // Read both windows independently of the result reported to Prose.
            input.switchOnDelivery = true
            let result = ticket.commit(Sample.word, stillCurrent: { true })
            let duplicate = ticket.commit(Sample.word, stillCurrent: { true })
            let state = try host.inspect()
            try require(result == .uncertain && duplicate == .uncertain && input.dispatches == 1 &&
                        state.writes == [1] && state.ranges == [Sample.caret] && state.focused == 1 &&
                        state.documents == [Sample.initial, inserted], "Late routing fault not detected exactly once")
            try checkReads(state)
            print("LIMIT  Forced retarget wrote window 2. Uncertain result, no retry or replacement reads.")
        }

        try exercise(host) { input, ticket in
            let other = try Session(app: app, in: stage)
            defer { other.close() }
            try other.start()
            try require(other.running?.processIdentifier != host.running?.processIdentifier,
                        "Second launch reused the original process")
            let result = ticket.commit(Sample.word, stillCurrent: { true })
            let original = try host.inspect()
            let replacement = try other.inspect()
            try require(result == .unavailable && input.dispatches == 0 &&
                        original.writes.isEmpty && replacement.writes.isEmpty &&
                        original.documents == originals && replacement.documents == originals &&
                        original.focused == nil && replacement.focused == 0,
                        "Did not refuse a foreground switch to a second instance")
            print("PASS  Same app bundle, different foreground PID, both processes unchanged")
        }
    }
}
