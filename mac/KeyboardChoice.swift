import Carbon.HIToolbox
import Foundation

// TISEnableInputSource accepting a request doesn't imply that the user has
// approved it. Always re-read the enabled list and use that exact new object.
@MainActor enum KeyboardChoice {
    private static func string(_ item:TISInputSource, _ key:CFString) -> String? {
        guard let value = TISGetInputSourceProperty(item,key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func flag(_ item:TISInputSource, _ key:CFString) -> Bool {
        guard let value = TISGetInputSourceProperty(item,key) else { return false }
        let boolean = Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue()
        return CFBooleanGetValue(boolean)
    }

    static func currentID() -> String? {
        guard let item = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return string(item,kTISPropertyInputSourceID)
    }

    static func source(_ id:String, selectable:Bool) -> TISInputSource? {
        guard !id.isEmpty, let list = TISCreateInputSourceList(nil,!selectable)?.takeRetainedValue()
        else { return nil }
        var found:TISInputSource?
        for i in 0..<CFArrayGetCount(list) {
            guard let pointer = CFArrayGetValueAtIndex(list,i) else { continue }
            let candidate = Unmanaged<TISInputSource>.fromOpaque(pointer).takeUnretainedValue()
            guard string(candidate,kTISPropertyInputSourceID) == id else { continue }
            guard found == nil, string(candidate,kTISPropertyBundleID) == id else { return nil }
            if selectable {
                guard flag(candidate,kTISPropertyInputSourceIsEnabled),
                      flag(candidate,kTISPropertyInputSourceIsSelectCapable) else { return nil }
            }
            found = candidate
        }
        return found
    }
}
