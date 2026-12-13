import AppKit
import SwiftUI

@main enum Installer {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--host-check") {
            let hosted = CommandLine.arguments.contains("--host-check")
            if hosted {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                app.finishLaunching()
            }
            Task { @MainActor in
                do {
                    if hosted { try await LaunchCheck.run() }
                    else { try await InstallerCheck.run() }
                    exit(0)
                }
                catch { fputs("FAIL  \(error.localizedDescription)\n", stderr); exit(1) }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(120))
            exit(2)
        }
        let app = NSApplication.shared
        let delegate = InstallerDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class InstallerDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let state = InstallerState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = NSHostingController(rootView: InstallView(state: state))
        let panel = NSWindow(contentViewController: host)
        panel.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        panel.title = "Install Prose"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.center()
        window = panel
        state.window = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        state.busy ? .terminateCancel : .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor final class InstallerState: ObservableObject {
    weak var window: NSWindow?
    @Published var busy = false
    @Published var failure = ""
    @Published var complete = false
    @Published var recovery: URL?
    @Published var shortcut: URL?
    @Published var confirmingRemoval = false
    @Published var removed = false
    let installation = Installation.currentUser()
    var upgrading: Bool { FileManager.default.fileExists(atPath: installation.target.path) }
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    func remove() {
        guard !busy, !complete, confirmingRemoval else { return }
        confirmingRemoval = false
        busy = true
        defer { busy = false }
        do {
            recovery = try installation.remove()
            failure = ""
            removed = true
            complete = true
        } catch { failure = error.localizedDescription }
    }

    func install() {
        guard !busy, !complete else { return }
        busy = true
        failure = ""
        window?.standardWindowButton(.closeButton)?.isEnabled = false
        Task { @MainActor in
            defer {
                self.busy = false
                self.window?.standardWindowButton(.closeButton)?.isEnabled = true
            }
            do {
                self.recovery = try await self.installation.install()
                self.complete = true
            } catch {
                self.failure = error.localizedDescription
            }
        }
    }
}

@MainActor struct InstallView: View {
    @ObservedObject var state: InstallerState
    private let accent = Color(red: 0.27, green: 0.34, blue: 0.78)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.removed ? "Prose is removed" : state.confirmingRemoval ? "Remove Prose Bar?" :
                         state.complete ? "Prose is installed" : state.upgrading ? "Update Prose Bar" : "Install Prose Bar")
                        .font(.system(size: 26, weight: .semibold))
                    Text("Version \(state.version)   ·   Apple silicon").foregroundStyle(.secondary)
                }
            }
            if state.removed {
                Text("Remove Prose Bar under Keyboard → Text Input → Edit if it still appears. Your preferences and speech models are unchanged.")
                if let folder = state.recovery {
                    Button("Show recovery folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                }
            } else if state.confirmingRemoval {
                Text("Switch to another keyboard and quit Prose Bar. Your installed copy and its shortcut will move to a recovery folder in your Library. Your preferences and speech models will stay on this Mac.")
            } else if state.complete {
                Text("Continue in Set up Prose to choose a speech engine and try a sentence. You can eject the disk image after closing this window.")
                HStack {
                    Button(state.shortcut == nil ? "Add shortcut to My Applications" : "Show shortcut") {
                        do {
                            let link = try state.installation.addShortcut()
                            state.shortcut = link
                            state.failure = ""
                            NSWorkspace.shared.activateFileViewerSelecting([link])
                        } catch { state.failure = error.localizedDescription }
                    }
                    Button("Show installed app") {
                        NSWorkspace.shared.activateFileViewerSelecting([state.installation.target])
                    }
                }
                if !state.failure.isEmpty { Text(state.failure).font(.callout).foregroundStyle(.secondary) }
                if let previous = state.recovery {
                    Button("Show the previous version in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([previous])
                    }
                }
            } else {
                Text("Install for this Mac account. Setup opens next so you can choose a speech engine and try the microphone.")
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text("~/Library/Input Methods/Prose Bar.app").textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                if !state.failure.isEmpty {
                    Text(state.failure).foregroundStyle(.primary).textSelection(.enabled)
                } else if state.upgrading {
                    Text("Quit Prose Bar before updating. A recovery copy stays in your Library.").foregroundStyle(.secondary)
                } else {
                    Text("You can enable direct insertion later in Keyboard settings.").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if state.upgrading && !state.complete && !state.confirmingRemoval {
                    Button("Remove…") { state.confirmingRemoval = true }
                }
                if state.busy {
                    ProgressView().controlSize(.small)
                    Text("Installing and opening setup…").foregroundStyle(.secondary)
                }
                Spacer()
                if state.confirmingRemoval {
                    Button("Keep Prose") { state.confirmingRemoval = false }.keyboardShortcut(.cancelAction)
                    Button("Move to recovery",role:.destructive) { state.remove() }
                } else {
                    if !state.complete {
                        Button("Cancel") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                    }
                    Button(state.complete ? "Done" : state.failure.isEmpty ? (state.upgrading ? "Update" : "Install") : "Try again") {
                        if state.complete { NSApp.terminate(nil) } else { state.install() }
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }.disabled(state.busy).controlSize(.large)
        }
        .font(.system(size: 14)).lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 32).padding(.top, 38).padding(.bottom, 26)
        .frame(width: 530, alignment: .leading).tint(accent)
    }
}
