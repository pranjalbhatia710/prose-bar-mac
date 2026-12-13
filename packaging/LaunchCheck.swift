import AppKit
import Carbon.HIToolbox

// Invoked only inside a clean, disposable hosted job. No prompting to select
// an input source. Never overwrite an existing application or change a user's
// current keyboard. Test the real register and launch closures in Install.swift.
@MainActor enum LaunchCheck {
    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted",
              env["RUNNER_OS"] == "macOS", env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac" else {
            throw InstallError("A disposable hosted runner is required.")
        }
        let user = Installation.currentUser()
        guard try Payload.metadata(user.target) == nil, !user.running() else {
            throw InstallError("An existing app or session is present. Refusing to replace it.")
        }
        let check = UUID().uuidString
        let result = FileManager.default.temporaryDirectory.appendingPathComponent("prose-ci-" + check)
        let readKeyboard = { () -> String? in
            guard let item = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                  let raw = TISGetInputSourceProperty(item,kTISPropertyInputSourceID) else { return nil }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        let existing = readKeyboard()
        let install = Installation(library:user.library, running:user.running, register:user.register, launch:{ url,args in
            guard args == ["--setup"] else { throw InstallError("Unexpected first launch arguments") }
            try await user.launch(url,args + ["--verify-window",check])
        })
        guard try await install.install() == nil else { throw InstallError("Unexpected previous copy") }
        let fresh = try Payload.folder(user.target)
        let installed = user.target.resolvingSymlinksInPath().path
        var keepForSpeech = false
        defer {
            try? FileManager.default.removeItem(at:result)
            if !keepForSpeech, !user.running(), let copy = try? Payload.folder(user.target), copy.st_dev == fresh.st_dev,
               copy.st_ino == fresh.st_ino, (try? Payload.verify(user.target,pinned:true)) != nil {
                try? FileManager.default.removeItem(at:user.target)
            }
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:Payload.id).first(where:{
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == installed
        }) else { throw InstallError("The installed Prose process was not found.") }
        defer { if !app.isTerminated { _ = app.terminate() } }
        for _ in 0..<100 {
            if app.isTerminated || FileManager.default.fileExists(atPath:result.path) { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard !app.isTerminated, app.isFinishedLaunching,
              let line = try? String(contentsOf:result,encoding:.utf8), line.hasPrefix("setup visible, server ready") else {
            throw InstallError("Installed app did not confirm the setup window and input server.")
        }
        let filter = [kTISPropertyInputSourceID as String:Payload.id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter,true)?.takeRetainedValue(),
              CFArrayGetCount(list) > 0 else { throw InstallError("Registered input source was not listed.") }
        try await SystemCheck.observe(sourceID:Payload.id)
        guard existing == readKeyboard() else { throw InstallError("Selected keyboard changed unexpectedly.") }
        print("PASS  Real install, TIS registration and listing, Launch Services opened the installed path,",line)
        guard app.terminate() else { throw InstallError("Runner app could not quit.") }
        for _ in 0..<40 {
            if app.isTerminated { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard app.isTerminated else { throw InstallError("Runner app still running.") }
        // Only the clean-install job needs this copy. The ephemeral VM is
        // discarded after the extracted executables finish their comparison.
        keepForSpeech = CommandLine.arguments.contains("--keep-for-speech")
        print("PASS  Selected input source unchanged, installed app quit normally.")
    }
}
