import AppKit
import Carbon.HIToolbox

/// Own on the main thread for as long as the shortcut is enabled.
final class GlobalShortcut {
    private let action: () -> Void
    private let keyID = EventHotKeyID(signature: 0x50727365, id: 1) // Prse
    private var hotKey: EventHotKeyRef?
    private var listener: EventHandlerRef?
    private var down = false

    init?(_ handler: @escaping () -> Void) {
        guard Thread.isMainThread else { return nil }
        action = handler
        let target = GetApplicationEventTarget()
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                    nil, &id) == noErr,
                  id.signature == owner.keyID.signature, id.id == owner.keyID.id
            else { return OSStatus(eventNotHandledErr) }
            let wasDown = owner.down
            owner.down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if owner.down && !wasDown { owner.action() }
            return noErr
        }
        guard InstallEventHandler(target, callback, events.count, events,
                Unmanaged.passUnretained(self).toOpaque(), &listener) == noErr,
              RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey | shiftKey),
                keyID, target, UInt32(kEventHotKeyExclusive), &hotKey) == noErr
        else { return nil }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let listener { RemoveEventHandler(listener) }
    }
}
