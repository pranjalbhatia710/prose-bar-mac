import AppKit
import Carbon.HIToolbox
import CryptoKit
import Darwin
import Security

struct InstallError: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

// Only replace a complete, independently signed app at a known location.
// A local signature protects sealed files. It doesn't identify a publisher.
enum Payload {
    static let name = "Prose Bar.app"
    static let id = "local.fieldnotes.inputmethod.ProseBar"
    static let file = "Contents/MacOS/ProseBar"
    static let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name)
    static let files = FileManager.default

    static func metadata(_ url: URL) throws -> stat? {
        var info = stat()
        // A trailing slash can cause lstat to follow a directory symlink.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if lstat(path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw InstallError("Couldn’t inspect \(url.lastPathComponent). Check its permissions.")
    }

    static func folder(_ url: URL, owned: Bool = true) throws -> stat {
        guard let entry = try metadata(url),
              entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              !owned || entry.st_uid == getuid() else {
            throw InstallError("Expected an ordinary folder at \(url.path). Check its owner and remove any links.")
        }
        return entry
    }

    static func inspect(_ url: URL) throws {
        for child in try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            guard let entry = try metadata(child) else { throw InstallError("The app changed during verification.") }
            let kind = entry.st_mode & mode_t(S_IFMT)
            if kind == mode_t(S_IFDIR) { try inspect(child) }
            else if kind != mode_t(S_IFREG) {
                throw InstallError("This copy contains a link or unexpected file. Use a fresh download.")
            }
        }
    }

    static func signature(_ url: URL) throws {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw InstallError("Couldn’t verify \(url.lastPathComponent). Download a fresh copy or check the existing installation.")
        }
    }

    static func verify(_ url: URL, pinned: Bool) throws -> Int {
        _ = try folder(url, owned: false)
        try inspect(url)
        try signature(url)
        let info = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        let executable = url.appendingPathComponent(file)
        guard let p = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String:Any],
              p["CFBundleIdentifier"] as? String == id, p["TISInputSourceID"] as? String == id,
              p["CFBundlePackageType"] as? String == "APPL", p["CFBundleExecutable"] as? String == "ProseBar",
              p["InputMethodServerControllerClass"] as? String == "ProseInputController",
              p["InputMethodConnectionName"] as? String == id + ".IMK_Connection",
              let version = p["CFBundleVersion"] as? String, let build = Int(version), build > 0,
              files.isExecutableFile(atPath: executable.path) else {
            throw InstallError("This app doesn’t match the Prose Bar input method.")
        }
        if pinned {
            // Pin the signed executable, which also seals Info.plist and CodeResources.
            let bytes = try Data(contentsOf: executable, options: .mappedIfSafe)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard digest == Bundle.main.infoDictionary?["ProseExecutableSHA256"] as? String else {
                throw InstallError("This app does not match the installer. Download a fresh disk image.")
            }
        }
        return build
    }

    static func verifiedSource() throws -> Int {
        try signature(Bundle.main.bundleURL)
        return try verify(source, pinned: true)
    }
}

@MainActor
struct Installation {
    let library: URL
    let running: @MainActor () -> Bool
    let register: @MainActor (URL) throws -> Void
    let launch: @MainActor (URL, [String]) async throws -> Void

    private var methods: URL { library.appendingPathComponent("Input Methods", isDirectory: true) }
    var target: URL { methods.appendingPathComponent(Payload.name, isDirectory: true) }

    // A user-requested shortcut follows the stable installation path across
    // upgrades. Never move the registered app or replace an existing item.
    func addShortcut() throws -> URL {
        _ = try Payload.verify(target,pinned:true)
        let dir = library.deletingLastPathComponent().appendingPathComponent("Applications",isDirectory:true)
        let files = FileManager.default
        if try Payload.metadata(dir) == nil {
            try files.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        _ = try Payload.folder(dir)
        let link = dir.appendingPathComponent(Payload.name)
        if try Payload.metadata(link) != nil {
            guard (try? files.destinationOfSymbolicLink(atPath:link.path)) == target.path else {
                throw InstallError("Your Applications folder already has an item named Prose Bar. It was left alone.")
            }
        } else {
            try files.createSymbolicLink(atPath:link.path,withDestinationPath:target.path)
        }
        return link
    }

    static func currentUser() -> Installation {
        Installation(library: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library"),
                     running: {
            NSRunningApplication.runningApplications(withBundleIdentifier: Payload.id).contains { !$0.isTerminated }
        }, register: { app in
            let status = TISRegisterInputSource(app as CFURL)
            guard status == noErr else {
                throw InstallError("macOS couldn’t register the input method (error \(status)).")
            }
        }, launch: { app, arguments in
            let options = NSWorkspace.OpenConfiguration()
            options.activates = true
            options.arguments = arguments
            NSApp.yieldActivation(toApplicationWithBundleIdentifier:Payload.id)
            let opened = try await NSWorkspace.shared.openApplication(at: app, configuration: options)
            guard opened.bundleIdentifier == Payload.id,
                  opened.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path else {
                throw InstallError("macOS opened a different copy of Prose Bar. Quit it and try again.")
            }
        })
    }

    private func destination(maximum: Int) throws -> stat? {
        _ = try Payload.folder(library)
        _ = try Payload.folder(methods)
        guard !running() else {
            throw InstallError("Switch to a different keyboard, quit Prose Bar from its menu, then try again.")
        }
        guard try Payload.metadata(target) != nil else { return nil }
        let old = try Payload.folder(target)
        guard try Payload.verify(target, pinned: false) <= maximum else {
            throw InstallError("A newer Prose Bar is already installed. It was left in place.")
        }
        return old
    }

    private func same(_ a: stat?, _ b: stat?) -> Bool {
        a?.st_dev == b?.st_dev && a?.st_ino == b?.st_ino
    }

    // Move the verified bundle into a new, private, recoverable directory.
    // A shortcut is ours only when it is an owned direct link to this path.
    func remove() throws -> URL {
        guard getuid() != 0, geteuid() == getuid() else {
            throw InstallError("Open Install Prose as your regular Mac user.")
        }
        let build = try Payload.verifiedSource()
        guard let old = try destination(maximum:build) else {
            throw InstallError("No installed copy was found.")
        }
        let files = FileManager.default
        let recovery = library.appendingPathComponent("Prose Removed " + UUID().uuidString,isDirectory:true)
        try files.createDirectory(at:recovery,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let saved = recovery.appendingPathComponent("Prose Bar.removed")
        guard same(old,try destination(maximum:build)), renamex_np(target.path,saved.path,UInt32(RENAME_EXCL)) == 0 else {
            throw InstallError("The installed app changed. Check Input Methods and try again.")
        }
        let folder = library.deletingLastPathComponent().appendingPathComponent("Applications",isDirectory:true)
        let link = folder.appendingPathComponent(Payload.name)
        if (try? Payload.folder(folder)) != nil, let entry = try? Payload.metadata(link),
           entry.st_uid == getuid(), entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK),
           (try? files.destinationOfSymbolicLink(atPath:link.path)) == target.path,
           same(entry,try? Payload.metadata(link)) {
            let held = recovery.appendingPathComponent("Shortcut.removed")
            _ = renamex_np(link.path,held.path,UInt32(RENAME_EXCL))
        }
        return recovery
    }

    // Keep both directories on the user's Library volume. RENAME_EXCL refuses
    // to overwrite a new arrival. RENAME_SWAP keeps the old bundle recoverable.
    func install() async throws -> URL? {
        guard getuid() != 0, geteuid() == getuid() else {
            throw InstallError("Open Install Prose as your regular Mac user.")
        }
        let build = try Payload.verifiedSource()
        let files = FileManager.default
        let mode: [FileAttributeKey:Any] = [.posixPermissions: 0o700]
        _ = try Payload.folder(library)
        if try Payload.metadata(methods) == nil {
            try files.createDirectory(at: methods, withIntermediateDirectories: false, attributes: mode)
        }
        let old = try destination(maximum: build)
        let stage = library.appendingPathComponent("Prose Backup " + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: mode)
        let candidate = stage.appendingPathComponent(Payload.name, isDirectory: true)
        var retainStage = false
        defer { if !retainStage { try? files.removeItem(at: stage) } }
        try files.copyItem(at: Payload.source, to: candidate)
        _ = try Payload.verify(candidate, pinned: true)
        let fresh = try Payload.folder(candidate)
        let flags = UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)
        guard same(old, try destination(maximum: build)),
              renamex_np(candidate.path, target.path, flags) == 0 else {
            throw InstallError("Couldn’t put Prose Bar in Input Methods. Check the folder and try again.")
        }
        // From here until a successful rollback the stage may hold the only
        // copy of the old app. Never erase it on a cleanup or error path.
        retainStage = true
        do {
            guard same(old, try Payload.metadata(candidate)), same(fresh, try Payload.metadata(target)) else {
                throw InstallError("The installation changed during the update.")
            }
            _ = try Payload.verify(target, pinned: true)
            try register(target)
            try await launch(target, ["--setup"])
        } catch {
            let reason = error.localizedDescription
            let current = try? Payload.metadata(target)
            let backup = try? Payload.metadata(candidate)
            guard same(fresh, current), same(old, backup),
                  renamex_np(target.path, candidate.path, flags) == 0 else {
                throw InstallError("\(reason) Automatic recovery failed. Check Input Methods and \(stage.path).")
            }
            retainStage = false
            if old != nil {
                do { try register(target) }
                catch { throw InstallError("\(reason) Restored the old app. Sign out and back in to refresh the input menu.") }
                throw InstallError("\(reason) The previous app was restored.")
            }
            throw InstallError("\(reason) The new copy was removed.")
        }
        guard old != nil else { retainStage = false; return nil }
        let saved = stage.appendingPathComponent("Prose Bar.previous", isDirectory: true)
        do { try files.moveItem(at: candidate, to: saved); return saved }
        catch { return candidate }
    }
}
