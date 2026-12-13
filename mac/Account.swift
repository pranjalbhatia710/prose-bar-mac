import Foundation

// Only read an explicitly linked user workspace. Never search other projects,
// load a shell program or put the credential into the application bundle.
@MainActor enum ProseAccount {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Prose Bar",isDirectory:true)
    private static func read(_ url: URL) -> String? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= 100000 else { return nil }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard let data = try? handle.read(upToCount:Int(info.st_size)), data.count == info.st_size else { return nil }
        return String(data:data,encoding:.utf8)
    }

    static func load(into api:ProseConnector, includeSamples:Bool = true) -> Bool {
        guard let directory = read(folder.appendingPathComponent("workspace"))?.trimmingCharacters(in:.newlines),
              directory.hasPrefix("/"), !directory.contains("\n"),
              let env = read(URL(fileURLWithPath:directory).appendingPathComponent(".env")) else { return false }
        let prefix = "SLASHY_API_KEY="
        let entries = env.split(whereSeparator:\.isNewline).filter { $0.hasPrefix(prefix) }
        guard entries.count == 1 else { return false }
        let key = String(entries[0].dropFirst(prefix.count))
        guard key.hasPrefix("slsh_live_"), key.utf8.count > 16, api.setSessionKey(key) else { return false }
        guard includeSamples else { return true }
        for channel in ["messages","email","slack","social"] {
            _ = api.setReferences(examples(channel),for:channel)
        }
        return true
    }
    static func examples(_ channel:String) -> [String] {
        guard let file = read(folder.appendingPathComponent(channel+".json")),
              let values = try? JSONDecoder().decode([String].self,from:Data(file.utf8)) else { return [] }
        return values
    }

    static func command(write:Bool) {
        let api = ProseConnector()
        guard load(into:api) else { print("No private Slashy configuration was loaded."); exit(2) }
        if !write {
            print("Private Slashy configuration loaded. Messages reference count:",api.referenceCount(for:"messages"))
            return
        }
        guard let data = try? FileHandle.standardInput.read(upToCount:131072),
              let request = try? JSONDecoder().decode(ApprovedDraft.self,from:data) else {
            print("Expected one JSON draft with text, app and intensity."); exit(2)
        }
        var metrics = DictationMetrics()
        metrics.request()
        api.send(request, firstText:{ metrics.firstToken() }) { result in
            switch result {
            case .success(let text):
                metrics.completed()
                if CommandLine.arguments.contains("--timing") {
                    FileHandle.standardError.write(Data((metrics.summary + "\n").utf8))
                }
                print(text)
                exit(0)
            case .failure(let error): print(error.localizedDescription); exit(3)
            }
        }
        withExtendedLifetime(api) { RunLoop.main.run(until:Date().addingTimeInterval(605)) }
        exit(3)
    }
}
