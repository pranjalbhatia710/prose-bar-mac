import AppKit
import Carbon.HIToolbox

// Called only by the disposable installer's --host-check. Query its own blank
// editor while the installed server is alive. Never enable or change keyboards.
@MainActor enum SystemCheck {
    private static func selectedID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func listed(_ id: String, includeDisabled: Bool) throws -> Bool {
        // A filtered lookup can return nil for zero matches. Check an
        // independently positive list before treating absence as evidence.
        guard let list = TISCreateInputSourceList(nil,includeDisabled)?.takeRetainedValue(),
              CFArrayGetCount(list) > 0 else {
            throw InstallError("Could not inspect the keyboard list.")
        }
        for i in 0..<CFArrayGetCount(list) {
            guard let ptr = CFArrayGetValueAtIndex(list,i) else { continue }
            let source = Unmanaged<TISInputSource>.fromOpaque(ptr).takeUnretainedValue()
            guard let value = TISGetInputSourceProperty(source,kTISPropertyInputSourceID) else { continue }
            if (Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String) == id { return true }
        }
        return false
    }

    static func observe(sourceID: String) async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted",
              env["RUNNER_OS"] == "macOS", env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac",
              CommandLine.arguments.contains("--host-check"),
              Bundle.main.bundleIdentifier == "local.fieldnotes.ProseBarInstaller",
              sourceID == Payload.id else {
            throw InstallError("The input-source probe requires the hosted installer check.")
        }
        // Positive control for the filtered, enabled-only query. Log no identifiers.
        guard let original = selectedID(), !original.isEmpty, original != sourceID,
              try listed(original, includeDisabled: false),
              try listed(sourceID, includeDisabled: true) else {
            throw InstallError("Missing active keyboard control or newly registered Prose input source.")
        }

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        field.isRichText = false
        let window = NSWindow(contentRect: field.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Blank Prose input check"
        window.contentView = field
        window.initialFirstResponder = field
        defer { window.close() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        _ = window.makeFirstResponder(field)

        var offered: Bool?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            guard selectedID() == original, field.string.isEmpty else {
                throw InstallError("The selected keyboard or blank fixture changed during observation.")
            }
            guard NSApp.isActive, window.isKeyWindow, window.firstResponder === field,
                  let context = field.inputContext, context.selectedKeyboardInputSource == original,
                  let choices = context.keyboardInputSources, choices.contains(original) else { continue }
            offered = choices.contains(sourceID)
            break
        }
        let enabled = try listed(sourceID, includeDisabled: false)
        let available = offered.map { $0 ? "yes" : "no" } ?? "unknown (no verified active context)"
        print("TIS  Prose registered, enabled=\(enabled), offered to blank field=\(available)")
        if !enabled {
            print("UNSUPPORTED  Live IMK delivery not run. Prose is absent from the enabled source list.")
        } else {
            print("UNSUPPORTED  Live IMK delivery not run. Prose is enabled but a different keyboard is selected.")
        }
        // LaunchCheck compares the keyboard to its preinstall value after this
        // window closes. Registration and service startup cannot prove delivery.
    }
}
