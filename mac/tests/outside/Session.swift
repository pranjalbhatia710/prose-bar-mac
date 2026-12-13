import AppKit

struct CheckFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw CheckFailure(message) }
}

// LaunchServices starts an actual application and delivers its windows to
// the running GUI session. No PID, eligibility or foreground callback is faked.
@MainActor final class Session {
    let app: URL
    private let box: Mailbox
    private(set) var running: NSRunningApplication?
    private var launchComplete = false
    private(set) var failed = false
    private(set) var calls = 0

    init(app: URL, in stage: URL) throws {
        self.app = app
        box = Mailbox(directory: stage.appendingPathComponent(UUID().uuidString, isDirectory: true))
        try FileManager.default.createDirectory(at: box.directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func wait(_ seconds: TimeInterval, for condition: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < end else { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.003))
        }
        return true
    }

    func start() throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = true
        config.arguments = ["--fixture-directory", box.directory.path]
        NSWorkspace.shared.openApplication(at: app, configuration: config) { result, _ in
            DispatchQueue.main.async {
                self.running = result
                self.launchComplete = true
            }
        }
        guard wait(8, for: { self.launchComplete }), let running,
              running.bundleIdentifier == Sample.bundle, running.bundleURL?.path == app.path,
              running.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw CheckFailure("LaunchServices did not return the dedicated test editor")
        }
        guard wait(6, for: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier
        }) else { throw CheckFailure("The test editor never became the foreground app") }
        // Let the foreground notification and WindowServer state settle before capture.
        guard wait(3, for: { self.exchange(.inspect)?.focused == 0 || self.failed }), !failed else {
            throw CheckFailure("First test editor never held key focus")
        }
        let state = try inspect()
        try require(state.windowNumbers.count == 2 && state.windowNumbers[0] > 0 &&
                    state.windowNumbers[1] > 0 && state.windowNumbers[0] != state.windowNumbers[1],
                    "Expected two different WindowServer windows")
        print("HOST  PID", state.pid, "windows", state.windowNumbers, "foreground, window 1 focused")
    }

    func close() {
        try? Data().write(to: box.stop, options: .atomic)
        guard let running, running.bundleIdentifier == Sample.bundle, running.bundleURL?.path == app.path else { return }
        if !wait(2, for: { running.isTerminated }) {
            _ = running.forceTerminate()
            _ = wait(1, for: { running.isTerminated })
        }
    }

    func inspect(_ request: Request = .inspect) throws -> Observation {
        if request != .inspect && exchange(request) == nil { throw CheckFailure("Editor action failed") }
        guard let state = exchange(.inspect) else { throw CheckFailure("Missing or invalid editor response") }
        return state
    }

    // All protocol witnesses are synchronous. A lost reply poisons the whole
    // run, including negative tests, so a timeout can never count as refusal.
    func exchange(_ request: Request) -> Observation? {
        guard !failed, let running, !running.isTerminated else {
            failed = true
            return nil
        }
        calls += 1
        do {
            try box.send(request, to: box.request)
            guard wait(2, for: {
                FileManager.default.fileExists(atPath: self.box.response.path) || running.isTerminated
            }), let state = try box.receive(Observation.self, at: box.response),
                state.pid == running.processIdentifier, state.bundle == Sample.bundle,
                state.documents.count == (request == .inspect ? 2 : 0), state.windowNumbers.count == 2,
                state.focused.map({ (0...1).contains($0) }) ?? true else {
                failed = true
                return nil
            }
            return state
        } catch {
            failed = true
            return nil
        }
    }
}
