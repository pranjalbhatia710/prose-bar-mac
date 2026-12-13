import Foundation

// Invoked by verify-dmg.sh directly from the mounted image. No NSApplication,
// real input registration, launch, clipboard, model download or home lookup.
@MainActor enum InstallerCheck {
    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw InstallError("Check failed. " + message) }
    }

    static func run() async throws {
        let files = FileManager.default
        let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("Prose Installer Check " + UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let library = scratch.appendingPathComponent("Library", isDirectory: true)
        try files.createDirectory(at: library, withIntermediateDirectories: false)
        let target = library.appendingPathComponent("Input Methods/" + Payload.name, isDirectory: true)
        let build = try Payload.verifiedSource()
        print("PASS  Verified installer and embedded Prose Bar build \(build).")

        enum Mode { case normal, registerError, openError, running }
        var mode = Mode.normal
        var events = [String]()
        let installer = Installation(library: library, running: { mode == .running }, register: { url in
            try require(url.path == target.path, "Registration escaped the temporary Library.")
            events.append("register")
            if mode == .registerError && events.count == 1 { throw InstallError("Fixture registration failed.") }
        }, launch: { url, arguments in
            try require(url.path == target.path, "Launch escaped the temporary Library.")
            try require(arguments == ["--setup"], "Launch did not request setup.")
            events.append("open")
            if mode == .openError { throw InstallError("Fixture launch failed.") }
        })
        @MainActor func expectFailure(_ selected: Mode, _ sequence: [String]) async throws {
            mode = selected
            events = []
            var rejected = false
            do { _ = try await installer.install() } catch { rejected = true }
            try require(rejected && events == sequence, "Unexpected outcome or calls \(events) in \(selected).")
        }

        try await expectFailure(.openError, ["register", "open"])
        try require(try Payload.metadata(target) == nil, "A failed first launch left an app behind.")
        mode = .normal
        events = []
        let first = try await installer.install()
        try require(first == nil && events == ["register","open"], "First installation failed.")
        let inode = try Payload.folder(target).st_ino
        _ = try Payload.verify(target, pinned: true)
        print("PASS  Isolated first install and failed-launch cleanup. Registration and launch simulated.")

        for (failure, sequence) in [(Mode.running, [String]()), (.registerError, ["register","register"]),
                                    (.openError, ["register","open","register"])] {
            try await expectFailure(failure, sequence)
            try require(try Payload.folder(target).st_ino == inode, "The original app was not restored.")
            _ = try Payload.verify(target, pinned: true)
        }
        mode = .normal
        events = []
        guard let old = try await installer.install() else { throw InstallError("Missing recovery copy.") }
        try require(try Payload.folder(old).st_ino == inode, "The recovery copy changed.")
        try require(try Payload.folder(target).st_ino != inode, "Update did not replace the directory.")
        try require(events == ["register","open"], "Update registration or launch count changed.")
        _ = try Payload.verify(target, pinned: true)
        print("PASS  Busy app refused, original inode restored on both failures, upgrade retained the prior app.")

        let shortcut = try installer.addShortcut()
        try require(try installer.addShortcut().path == shortcut.path, "Duplicate shortcut")
        try require(shortcut.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path, "Shortcut misdirected")
        mode = .running
        try require((try? installer.remove()) == nil, "Removed a running copy")
        mode = .normal
        let backup = try installer.remove()
        _ = try Payload.verify(backup.appendingPathComponent("Prose Bar.removed"),pinned:true)
        try require(try Payload.metadata(target) == nil && Payload.metadata(shortcut) == nil, "Dangling shortcut after removal")
        try require(try files.destinationOfSymbolicLink(atPath:backup.appendingPathComponent("Shortcut.removed").path) == target.path,
                    "Shortcut did not follow its app into recovery")
        try require((try? installer.remove()) == nil, "Removed the same app twice")
        _ = try await installer.install()
        try files.createSymbolicLink(atPath:shortcut.path,withDestinationPath:old.path)
        _ = try installer.remove()
        try require(try files.destinationOfSymbolicLink(atPath:shortcut.path) == old.path, "Unrelated shortcut was moved")
        try files.removeItem(at:shortcut)
        _ = try await installer.install()
        try files.createDirectory(at:shortcut,withIntermediateDirectories:false)
        let unrelated = try Payload.folder(shortcut)
        _ = try installer.remove()
        try require(try Payload.folder(shortcut).st_ino == unrelated.st_ino, "Unrelated app was moved")
        try files.removeItem(at:shortcut)
        _ = try await installer.install()
        print("PASS  Recoverable removal, running and absent refusals, unrelated shortcut and app preserved.")
        let existing = Data("existing".utf8)
        try existing.write(to:shortcut)
        var collision = false
        do { _ = try installer.addShortcut() } catch { collision = true }
        let after = try Data(contentsOf:shortcut)
        try require(collision && after == existing, "Shortcut overwrote an existing app.")
        print("PASS  Optional Applications shortcut resolved to this build. Existing item untouched.")

        // Corrupt only a disposable installed resource. An otherwise plausible
        // app with the right identifier must still fail the signature check.
        let rules = target.appendingPathComponent("Contents/Resources/rules.js")
        try Data("corrupted fixture".utf8).write(to: rules, options: .atomic)
        try await expectFailure(.normal, [])
        try require(try Data(contentsOf: rules) == Data("corrupted fixture".utf8), "Damaged app was replaced.")
        try files.removeItem(at: target)
        try files.createSymbolicLink(at: target, withDestinationURL: Payload.source)
        try await expectFailure(.normal, [])
        _ = try files.destinationOfSymbolicLink(atPath: target.path)
        print("PASS  Damaged resources and a linked destination were rejected before registration.")
    }
}
