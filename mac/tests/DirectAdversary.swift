import AppKit
import Carbon.HIToolbox
import InputMethodKit

// Two synthetic fields in one process. Exercise the shipping MacClient and
// Insertion with no real windows, input source, clipboard or keyboard events.
@MainActor enum DirectAdversary {
    static func run() {
        var failures = 0
        func test(_ name: String, _ body: (FieldPair, Insertion) -> Bool) {
            let pair = FieldPair()
            let client = pair.editor()
            guard let ticket = Insertion(client) else { preconditionFailure("fixture capture: " + name) }
            let passed = withExtendedLifetime(client) { body(pair, ticket) }
            if !passed { failures += 1 }
            print(passed ? "PASS " : "FAIL ", name, "dispatches by field", pair.writes)
        }
        test("Unchanged identifier and caret") { pair, ticket in
            ticket.commit("BLUE ", stillCurrent: { true }) == .inserted &&
            pair.writes == [0] && pair.fields == ["BLUE RED SUN", "RED SUN"]
        }
        test("Different field identifier before commit") { pair, ticket in
            pair.active = 1
            return ticket.commit("BLUE ", stillCurrent: { true }) == .unavailable && pair.untouched
        }
        test("Canonically equivalent but byte-distinct identifiers before commit") { pair, ticket in
            pair.tokens[1] = "Cafe\u{301}"
            precondition(pair.tokens[0] == pair.tokens[1] &&
                         !pair.tokens[0].utf8.elementsEqual(pair.tokens[1].utf8))
            pair.active = 1
            return ticket.commit("BLUE ", stillCurrent: { true }) == .unavailable && pair.untouched
        }
        // The approval callback only arms a one-shot race. The actual change
        // happens when MacClient next queries the foreground PID, before IMK
        // receives insertText. Unlike a misbehaving host, this client always
        // honors explicit ranges and gives each field its own token.
        test("Different field during final foreground lookup") { pair, ticket in
            let outcome = ticket.commit("BLUE ") {
                pair.onForeground = { $0.active = 1 }
                return true
            }
            return pair.active == 1 && outcome != .inserted && pair.untouched
        }
        test("Selection appeared during final foreground lookup") { pair, ticket in
            let sun = NSRange(location: 4, length: 3)
            let outcome = ticket.commit("BLUE ") {
                pair.onForeground = { $0.selection = sun }
                return true
            }
            return pair.selection == sun && outcome != .inserted && pair.untouched
        }
        // Hold the host field, caret, content and revision constant. Only the
        // draft generation can change while the last document read is in flight.
        for discard in [false, true] {
            test(discard ? "Discard during final read" : "Approval retained during final read") { pair, ticket in
                var generation = 1
                var fired = false
                let outcome = ticket.commit("BLUE ") {
                    if !fired {
                        pair.onRead = {
                            fired = true
                            if discard { generation += 1 }
                        }
                    }
                    return generation == 1
                }
                guard fired else { return false }
                if discard { return outcome == .unavailable && pair.untouched }
                return outcome == .inserted && pair.writes == [0] &&
                       pair.fields == ["BLUE RED SUN", "RED SUN"]
            }
        }
        let empty = FieldPair()
        empty.fields[0] = ""
        empty.noEmptyRead = true
        let editor = empty.editor()
        if let ticket = Insertion(editor) {
            let outcome = withExtendedLifetime(editor) { ticket.commit("BLUE", stillCurrent: { true }) }
            precondition(outcome == .inserted && empty.writes == [0] && empty.fields == ["BLUE", "RED SUN"])
            print("PASS  Empty field with nil zero-length read inserted once.")
        } else {
            precondition(empty.writes.isEmpty)
            print("LIMIT  Empty field with nil zero-length read refused direct insertion.")
        }
        precondition(failures == 0, "Direct adversary failures: \(failures)")
    }
}

@MainActor private final class FieldPair: NSObject, @preconcurrency IMKTextInput {
    var active = 0
    var tokens = ["Caf\u{e9}", "field-B"]
    var fields = ["RED SUN", "RED SUN"]
    var selection = NSRange(location: 0, length: 0)
    var onForeground: ((FieldPair) -> Void)?
    var onRead: (() -> Void)?
    var noEmptyRead = false
    private(set) var writes: [Int] = []
    var untouched: Bool { writes.isEmpty && fields == ["RED SUN", "RED SUN"] }

    func editor() -> MacClient {
        MacClient(self) {
            let change = self.onForeground
            self.onForeground = nil
            change?(self)
            return ("com.apple.TextEdit", 271, "Synthetic editor")
        }
    }
    func bundleIdentifier() -> String? { "com.apple.TextEdit" }
    func uniqueClientIdentifierString() -> String? { tokens[active] }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool {
        property == TSMDocumentPropertyTag(kTSMDocumentSupportDocumentAccessPropertyTag)
    }
    func selectedRange() -> NSRange { selection }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func length() -> Int { fields[active].utf16.count }
    func string(from range: NSRange, actualRange: NSRangePointer?) -> String? {
        let callback = onRead
        onRead = nil
        callback?()
        if noEmptyRead && range.length == 0 { return nil }
        guard let region = Range(range, in: fields[active]) else { return nil }
        actualRange?.pointee = range
        return String(fields[active][region])
    }
    func insertText(_ string: Any?, replacementRange range: NSRange) {
        writes.append(active)
        guard let words = string as? String, let region = Range(range, in: fields[active]) else { return }
        fields[active] = fields[active].replacingCharacters(in: region, with: words)
        selection = NSRange(location: range.location + words.utf16.count, length: 0)
    }
    func setMarkedText(_ string: Any?, selectionRange: NSRange, replacementRange: NSRange) {
        preconditionFailure("unexpected composition")
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>?) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int,
                    lineHeightRectangle: UnsafeMutablePointer<NSRect>?) -> [AnyHashable: Any]? { nil }
    func validAttributesForMarkedText() -> [Any]? { [] }
    func overrideKeyboard(withKeyboardNamed name: String?) { preconditionFailure("unexpected keyboard override") }
    func selectMode(_ identifier: String?) { preconditionFailure("unexpected input mode change") }
    func supportsUnicode() -> Bool { true }
    func windowLevel() -> CGWindowLevel { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
}
