import AppKit
import CryptoKit

/// Only the speech recognizer consumes this list. Never add it to rewrite requests.
@MainActor enum Vocabulary {
    private static let limit = 100
    private static let byteLimit = 32_768

    private enum Problem: Error {
        case tooLong, tooMany, invalid(Int), unavailable

        var message: String {
            switch self {
            case .tooLong: return "Paste a shorter list."
            case .tooMany: return "Keep up to 100 different phrases."
            case .invalid(let n): return "Check line \(n). Use short phrases only."
            case .unavailable: return "Check access to Prose Bar in Application Support."
            }
        }
    }

    private static func phrases(_ raw: String) throws -> [String] {
        guard raw.utf8.count <= byteLimit else { throw Problem.tooLong }
        var result = [String](), seen = Set<String>()
        for (index,line) in raw.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline).enumerated() {
            let parts = line.split(whereSeparator:\.isWhitespace)
            guard !parts.isEmpty else { continue }
            let phrase = parts.joined(separator:" ").precomposedStringWithCanonicalMapping
            // Reject common credential formats as well as assignments, URLs and opaque tokens.
            guard parts.count <= 5, phrase.count <= 48, phrase.utf8.count <= 192,
                  phrase.contains(where:\.isLetter),
                  phrase.range(of:#"^[\p{L}\p{M}\p{N} .’'&+#-]+$"#,options:.regularExpression) != nil,
                  phrase.range(of:#"(?i)(\.env\b|\b(?:sk-|ghp-|xox[baprs]-|bearer\b|password\b|passcode\b|api[ -]?key\b|secret\b|token\b)|[a-z0-9.-]{24,}|[0-9]{6,})"#,options:.regularExpression) == nil
            else { throw Problem.invalid(index + 1) }
            if seen.insert(phrase.lowercased()).inserted { result.append(phrase) }
            guard result.count <= limit else { throw Problem.tooMany }
        }
        return result
    }

    // Never pool unrelated apps under the fallback host identifier.
    private static func file(for appID: String, root: URL) -> URL? {
        guard !appID.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, appID != "unknown" else { return nil }
        let key = SHA256.hash(data:Data(appID.utf8)).map { String(format:"%02x",$0) }.joined()
        return root.appendingPathComponent("Vocabulary",isDirectory:true).appendingPathComponent(key)
    }

    private static func checkFolder(_ url: URL, creating: Bool) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        for folder in [directory.deletingLastPathComponent(),directory] {
            var info = stat()
            if lstat(folder.path,&info) != 0 {
                guard errno == ENOENT else { throw Problem.unavailable }
                if !creating { return }
                try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                guard lstat(folder.path,&info) == 0 else { throw Problem.unavailable }
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
                  folder != directory || info.st_mode & 0o077 == 0 else { throw Problem.unavailable }
        }
    }

    private static func read(_ url: URL) throws -> [String] {
        try checkFolder(url,creating:false)
        let fd = open(url.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return [] }
        guard fd >= 0 else { throw Problem.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size <= byteLimit,
              let data = try FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:byteLimit),
              data.count == info.st_size, let raw = String(data:data,encoding:.utf8) else { throw Problem.unavailable }
        return try phrases(raw)
    }

    private static func save(_ words: [String], to url: URL) throws {
        let fm = FileManager.default
        try checkFolder(url,creating:!words.isEmpty)
        if words.isEmpty {
            guard unlink(url.path) == 0 || errno == ENOENT else { throw Problem.unavailable }
            return
        }
        try Data(words.joined(separator:"\n").utf8).write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }

    static func load(for appID: String) -> [String] {
        guard let url = file(for:appID,root:ProseAccount.folder) else { return [] }
        return (try? read(url)) ?? []
    }

    static func present(for appID: String, name: String) {
        NSApp.activate()
        let dialog = NSAlert()
        dialog.messageText = "Vocabulary for \(name)"
        guard let url = file(for:appID,root:ProseAccount.folder) else {
            dialog.informativeText = "Focus a window in the app you want to dictate into, then try again."
            dialog.runModal()
            return
        }
        guard let words = try? read(url) else {
            dialog.informativeText = "Prose couldn’t open this list. " + Problem.unavailable.message
            dialog.runModal()
            return
        }
        dialog.informativeText = "Help speech recognition with names like Prose, Slashy or MuJoCo. Enter one phrase per line, up to five words and 48 characters. Leave out passwords and keys."
        let editor = Editor()
        editor.show(words,dialog:dialog,url:url)
    }

    @MainActor private final class Editor: NSObject, NSTextViewDelegate {
        let text = NSTextView(frame:NSRect(x:0,y:0,width:364,height:152))
        let status = NSTextField(labelWithString:"")
        let reset = NSButton()
        var saveButton: NSButton!

        func show(_ words: [String], dialog: NSAlert, url: URL) {
            saveButton = dialog.addButton(withTitle:"Save for this app")
            saveButton.keyEquivalent = "s"
            saveButton.keyEquivalentModifierMask = .command
            dialog.addButton(withTitle:"Cancel")
            let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:380,height:160))
            scroll.borderType = .bezelBorder
            scroll.hasVerticalScroller = true
            scroll.heightAnchor.constraint(equalToConstant:160).isActive = true
            text.isRichText = false
            text.allowsUndo = true
            text.isAutomaticSpellingCorrectionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.isContinuousSpellCheckingEnabled = false
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.textContainerInset = NSSize(width:6,height:7)
            text.font = .systemFont(ofSize:14)
            text.setAccessibilityLabel("Vocabulary, one phrase per line")
            text.string = words.joined(separator:"\n")
            text.delegate = self
            scroll.documentView = text
            reset.title = "Clear list"
            reset.bezelStyle = .rounded
            reset.target = self
            reset.action = #selector(clear)
            let row = NSStackView(views:[status,NSView(),reset])
            let note = NSTextField(wrappingLabelWithString:"This list stays on this Mac and helps only with dictation in this app. If you enable Prose API, the finished transcript can go to Slashy.")
            note.preferredMaxLayoutWidth = 380
            for label in [status,note] { label.font = .systemFont(ofSize:12); label.textColor = .secondaryLabelColor }
            let stack = NSStackView(views:[scroll,row,note])
            stack.orientation = .vertical
            stack.spacing = 8
            for view in [scroll,row,note] { view.widthAnchor.constraint(equalToConstant:380).isActive = true }
            stack.frame.size = stack.fittingSize
            dialog.accessoryView = stack
            dialog.window.initialFirstResponder = text
            refresh()
            while dialog.runModal() == .alertFirstButtonReturn {
                do {
                    try save(phrases(text.string),to:url)
                    return
                } catch {
                    dialog.informativeText = "Couldn’t save this list. " + Problem.unavailable.message
                }
            }
        }

        @objc func clear() {
            text.insertText("",replacementRange:NSRange(location:0,length:text.string.utf16.count))
            text.window?.makeFirstResponder(text)
            refresh()
        }
        func textDidChange(_ notification: Notification) { refresh() }
        func refresh() {
            reset.isEnabled = !text.string.isEmpty
            do {
                let count = try phrases(text.string).count
                status.stringValue = "\(count) of \(limit) phrases"
                status.textColor = .secondaryLabelColor
                saveButton.isEnabled = true
            } catch {
                status.stringValue = (error as? Problem)?.message ?? "Check your list."
                status.textColor = .systemRed
                saveButton.isEnabled = false
            }
        }
    }

    static func selfTest() {
        let words = try! phrases("  MuJoCo \r\n\nmujoco\nGran   Vía\nProse\nSlashy")
        precondition(words == ["MuJoCo","Gran Vía","Prose","Slashy"])
        precondition((try? phrases("  \n")) == [])
        let full = (1...limit).map { "Name \($0)" }.joined(separator:"\n")
        precondition((try? phrases(full))?.count == limit)
        for bad in [full + "\nExtra","one two three four five six","passcode 123456","API key","name=value"] {
            precondition((try? phrases(bad)) == nil)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let first = file(for:"test.first",root:root)!, second = file(for:"test.second",root:root)!
        precondition(file(for:"unknown",root:root) == nil)
        try! save(words,to:first)
        precondition((try? read(first)) == words && (try? read(second)) == [])
        try! save([],to:first)
        precondition(!FileManager.default.fileExists(atPath:first.path))
        print("PASS  Local vocabulary normalized phrases, rejected invalid input, isolated apps and cleared saved words.")
    }
}
