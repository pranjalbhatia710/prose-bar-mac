import AppKit

// A regular foreground app yields to the accessory app in the same way the
// installer does. No synthetic input, TCC changes or changes to the payload.
@main @MainActor final class FocusHost: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let host = FocusHost()
        app.setActivationPolicy(.regular)
        app.delegate = host
        withExtendedLifetime(host) { app.run() }
    }

    private var owner: NSWindow?
    func applicationDidFinishLaunching(_ note: Notification) {
        let args = CommandLine.arguments
        guard args.count == 5, ["--pad-check","--record-check"].contains(args[2]),
              ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted",
              Bundle.main.bundleIdentifier == "local.fieldnotes.FocusHost" else { exit(2) }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:100),
                              styleMask:[.titled],backing:.buffered,defer:false)
        owner = window
        window.title = "Prose window test"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        Task { @MainActor in
            for _ in 0..<60 {
                if NSApp.isActive && window.isKeyWindow { break }
                try? await Task.sleep(for:.milliseconds(50))
            }
            print("Focus host ready",NSApp.isActive,window.isKeyWindow)
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/usr/bin/open")
            process.arguments = ["-n","-W","--stdout",args[3]+"/out","--stderr",args[3]+"/err",
                                 "--env","GITHUB_ACTIONS=true","--env","RUNNER_ENVIRONMENT=github-hosted",
                                 "--env","RUNNER_TEMP="+args[4],"--env","PROSE_PRECISION=1",
                                 args[1],"--args",args[2]]
            process.terminationHandler = { task in exit(task.terminationStatus) }
            NSApp.yieldActivation(toApplicationWithBundleIdentifier:"local.fieldnotes.inputmethod.ProseBar")
            do { try process.run() } catch { exit(2) }
        }
    }
}
