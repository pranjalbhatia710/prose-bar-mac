import AppKit
import Carbon.HIToolbox
import InputMethodKit

// Not included in the installer or app. Never press Allow, dismiss an OS
// prompt, send keyboard events or inspect any host except our blank fixture.
@main @MainActor enum LiveProbe {
    private static let id = "local.fieldnotes.inputmethod.ProseSystemTest"

    private static func active() -> String? {
        guard let input = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(input,kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func announced(_ text:String) { print(text); fflush(stdout) }

    private static func wait(_ seconds:Double, _ condition:()->Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if condition() { return true }
            RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        } while ProcessInfo.processInfo.systemUptime < end
        return condition()
    }

    static func main() {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted",
              env["RUNNER_OS"] == "macOS", env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac",
              env["GITHUB_EVENT_NAME"] == "workflow_dispatch", Bundle.main.bundleIdentifier == id,
              CommandLine.arguments.count == 3 else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let destination = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let stage = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
        guard destination.lastPathComponent.hasPrefix("ProseOutside-"), Bundle(url:destination)?.bundleIdentifier == Sample.bundle,
              stage.deletingLastPathComponent().path == env["RUNNER_TEMP"] else { exit(2) }
        alarm(38)
        do {
            if try exercise(destination,stage) { announced("PASS  macOS delivered the controlled phrase through live IMK") }
            else { exit(3) }
        } catch let failure as CheckFailure {
            announced("FAIL  " + failure.message)
            exit(1)
        } catch {
            announced("FAIL  Controlled host setup")
            exit(1)
        }
    }

    private static func exercise(_ destination:URL, _ stage:URL) throws -> Bool {
        guard let original = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let originalID = active(), originalID != id else { throw CheckFailure("Missing original keyboard") }
        let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
        try require(status == noErr,"The test keyboard did not register")
        guard let input = KeyboardChoice.source(id,selectable:false),
              KeyboardChoice.source(id,selectable:true) == nil else {
            throw CheckFailure("Expected exactly one freshly registered, disabled test keyboard")
        }
        let server = IMKServer(name:id+".IMK_Connection",bundleIdentifier:id)
        defer { withExtendedLifetime(server) {} }
        guard server != nil else { throw CheckFailure("No IMK server") }
        let host = try Session(app:destination,in:stage)
        defer { host.close() }
        try host.start()
        UserDefaults.standard.register(defaults:["ProseInsertionHosts":[Sample.bundle:destination.path]])
        let originalState = try host.inspect()
        let untouched = [Sample.initial, Sample.initial]
        try require(originalState.documents == untouched && originalState.focused == 0,"Unexpected fixture")
        announced("REGISTERED  One normal enable request. No prompt will be answered. Eight second limit.")
        alarm(8)
        let enabled = TISEnableInputSource(input)
        alarm(23)
        guard enabled == noErr else {
            announced("UNSUPPORTED  Enable returned \(enabled). No keyboard selection, insertion or retry.")
            return false
        }
        defer {
            if active() == id { _ = TISSelectInputSource(original) }
            if let approved = KeyboardChoice.source(id,selectable:true) {
                _ = TISDisableInputSource(approved)
            }
            if active() != originalID { announced("FAIL  Original keyboard was not restored"); exit(1) }
            announced("CLEANUP  Original keyboard verified")
        }
        announced("REQUESTED  macOS accepted the request. Looking for a selectable source.")
        guard wait(5,{ KeyboardChoice.source(id,selectable:true) != nil }),
              let approved = KeyboardChoice.source(id,selectable:true),
              KeyboardChoice.currentID() == originalID else {
            let state = try host.inspect()
            try require(state.documents == untouched && state.writes.isEmpty,"An unapproved request changed text")
            announced("UNSUPPORTED  No verified selectable keyboard in five seconds. No selection or insertion attempted.")
            return false
        }
        announced("ENABLED  macOS lists the fresh input source as enabled and selectable")
        let selected = TISSelectInputSource(approved)
        guard selected == noErr, wait(1,{ active() == id }) else {
            announced("UNSUPPORTED  Selection unavailable, status \(selected). No insert.")
            return false
        }
        announced("SELECTED  macOS reports the test keyboard is active")
        _ = try host.inspect(.activateContext)
        guard wait(3,{ ProseInputController.front != nil }), let client = ProseInputController.front else {
            announced("UNSUPPORTED  No system input session arrived for the fixture")
            return false
        }
        guard let ticket = Insertion(client,accept:{ $0.content == Sample.initial && $0.selection == Sample.caret }) else {
            announced("UNSUPPORTED  " + (client.reason ?? "No matching fixture cursor"))
            return false
        }
        let result = ticket.commit(Sample.word,stillCurrent:{ active() == id })
        let after = try host.inspect()
        try require(result == .inserted && after.documents == ["🟦BLUE SUN", Sample.initial] &&
                    after.focused == 0 && after.writes.isEmpty, "Real IMK result or transport mismatch")
        let undone = try host.inspect(.undo)
        try require(undone.documents == untouched, "Native Undo changed the original")
        guard let second = Insertion(client,accept:{ $0.content == Sample.initial && $0.selection == Sample.caret }) else {
            throw CheckFailure("Could not bind second ticket after Undo")
        }
        let before = try host.inspect(.selectSun)
        try require(before.selection == Sample.sun && before.documents == untouched, "Failed selection control")
        let refused = second.commit(Sample.word,stillCurrent:{ active() == id })
        let final = try host.inspect()
        try require(refused == .unavailable && final.documents == untouched && final.selection == Sample.sun &&
                    final.writes.isEmpty, "The changed selection was not preserved")
        announced("PASS  System client inserted once. Native Undo and selection refusal verified")
        return true
    }
}
