import AppKit

@MainActor enum PadCheck {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ note:String) { errorDescription = note }
    }
    static func wait(_ seconds:Double) async throws { try await Task.sleep(for:.seconds(seconds)) }

    static func ready(_ pad:ProsePad) async throws {
        for tick in 0..<80 {
            if tick == 3 || tick == 35 {
                // A shell-launched UIElement may still be activating when
                // makeKeyAndOrderFront returns, especially on a hosted desktop.
                NSApp.activate()
                pad.window?.makeKeyAndOrderFront(nil)
                pad.window?.contentView?.layoutSubtreeIfNeeded()
            }
            if pad.window?.isKeyWindow == true, pad.field.window === pad.window {
                pad.window?.makeFirstResponder(pad.field)
                guard pad.editor?.snapshot() != nil else { throw Failure("Pad has no editable native field") }
                return
            }
            try await wait(0.05)
        }
        print("Pad activation",NSApp.isActive,"visible",pad.window?.isVisible == true,
              "key",pad.window?.isKeyWindow == true,"attached",pad.field.window === pad.window)
        throw Failure("Pad did not become key")
    }

    static func styles(_ pad:ProsePad, scene:((String)->Void)? = nil) async throws {
        let sample = ProsePad.example
        guard pad.field.string.isEmpty else { throw Failure("The scratchpad was not empty") }
        pad.select(.messages)
        pad.sample()
        guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Example did not populate") }
        scene?("original")
        try await wait(scene == nil ? 0.12 : 1.55)
        var variants = Set<String>()
        for channel in [Channel.messages,.email] {
            pad.select(channel)
            try await wait(scene == nil ? 0.07 : 0.52)
            pad.review()
            guard let item = pad.preview else { throw Failure(channel.label+" review missing. "+pad.notice) }
            scene?(channel == .messages ? "messages" : "email")
            pad.apply(item)
            guard pad.field.string == sample && pad.preview != nil else { throw Failure("Applied an unseen suggestion") }
            for _ in 0..<50 {
                if pad.visibleEdit { break }
                try await wait(0.04)
            }
            guard pad.visibleEdit, item.after.contains("by noon on Tuesday"),
                  item.after.contains("revised drawings"), item.before == sample,
                  pad.field.string == sample else { throw Failure("Review lost a fact or modified the field") }
            variants.insert(item.after)
            if scene != nil { try await wait(1.08) }
            pad.apply(item)
            guard pad.field.string.utf8.elementsEqual(item.after.utf8), pad.preview == nil,
                  pad.field.undoManager?.canUndo == true else { throw Failure("Apply did not write once. "+pad.notice) }
            scene?(channel == .messages ? "applied" : "deadline")
            try await wait(scene == nil ? 0.08 : 1.22)
            pad.undo()
            guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Undo did not restore original bytes") }
            pad.apply(item)
            guard pad.field.string.utf8.elementsEqual(sample.utf8) else { throw Failure("Stale approval replayed") }
            scene?(channel == .messages ? "restored" : "recovered")
            print("PASS  Native Pad",channel.label,"→",item.after,"deadline held, exact undo, stale Apply declined")
            try await wait(scene == nil ? 0.08 : 1.18)
        }
        guard variants.count == 2 else { throw Failure("The two styles produced the same result") }
    }

    static func run() async -> Bool {
        let board = NSPasteboard.withUniqueName()
        let model = BarState(pasteboard:board)
        let pad = ProsePad.shared
        pad.show(state:model)
        defer { pad.window?.close(); board.releaseGlobally() }
        do {
            try await ready(pad)
            try await styles(pad)
            pad.select(.slack)
            pad.review()
            guard let earlier = pad.preview else { throw Failure("Work chat review missing") }
            pad.select(.email)
            guard let latest = pad.preview, latest.version != earlier.version else { throw Failure("Stale style") }
            try await wait(1)
            pad.apply(earlier)
            guard pad.field.string == ProsePad.example, pad.preview?.version == latest.version else {
                throw Failure("An old style selection was accepted")
            }
            pad.keep()
            guard pad.preview == nil && pad.field.string == ProsePad.example else { throw Failure("Keep changed draft") }
            print("PASS  Work chat → email while reviewing, old gesture invalidated, exact original kept")
            return true
        } catch {
            print("FAIL  Native Pad",error.localizedDescription)
            return false
        }
    }
}
