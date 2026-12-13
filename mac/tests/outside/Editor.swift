import AppKit
import Darwin

// Test-only recipient. A request can affect only one of these two native
// NSTextViews. The reported target follows AppKit's actual first responder.
@MainActor private final class Editor: NSObject, NSApplicationDelegate {
    private let mailbox: Mailbox
    private var windows: [NSWindow] = []
    private var views: [NSTextView] = []
    private var writes: [Int] = []
    private var ranges: [NSRange] = []
    private var lengths: [Int] = []
    private var reads: [Int] = []

    init(_ mailbox: Mailbox) {
        self.mailbox = mailbox
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for i in 0..<2 {
            let offset = CGFloat(100 + 40 * i)
            let frame = NSRect(x: offset, y: offset, width: 320, height: 100)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            let text = NSTextView(frame: NSRect(origin: .zero, size: frame.size))
            text.isRichText = false
            text.isEditable = true
            text.allowsUndo = true
            window.title = "Synthetic Prose editor \(i + 1)"
            window.contentView = text
            window.initialFirstResponder = text
            window.orderFront(nil)
            windows.append(window)
            views.append(text)
        }
        NSApp.activate()
        reset()
        poll()
    }

    private var focused: Int? {
        guard NSApp.isActive, let window = NSApp.keyWindow, window.isKeyWindow, window.isVisible,
              let index = windows.firstIndex(where: { $0 === window }),
              window.firstResponder === views[index], views[index].window === window else { return nil }
        return index
    }

    private func focus(_ i: Int) {
        windows[i].makeKeyAndOrderFront(nil)
        _ = windows[i].makeFirstResponder(views[i])
        views[i].setSelectedRange(Sample.caret)
    }

    private func reset() {
        for view in views {
            view.string = Sample.initial
            view.setSelectedRange(Sample.caret)
            view.undoManager?.removeAllActions()
        }
        writes.removeAll()
        ranges.removeAll()
        lengths.removeAll()
        reads.removeAll()
        focus(0)
    }

    private func handle(_ request: Request) -> Observation {
        var count: Int?
        var fragment: String?
        switch request {
        case .inspect, .metadata: break
        case .length:
            if let index = focused {
                lengths.append(index)
                count = views[index].textStorage?.length
            }
        case let .substring(range):
            if let index = focused {
                reads.append(index)
                let value = views[index].string
                if let region = Range(range, in: value) { fragment = String(value[region]) }
            }
        case .reset: reset()
        case .activateContext:
            if let index = focused { views[index].inputContext?.activate() }
        case .focusSecond: focus(1)
        case .selectSun: views[0].setSelectedRange(Sample.sun)
        case .undo: views[0].undoManager?.undo()
        case let .insert(word, range, switchOnDelivery):
            // Negative control. This transport can deliberately retarget a
            // message after dispatch. It still honors the caller's exact range.
            if switchOnDelivery { focus(1) }
            guard let index = focused, word == Sample.word, range == Sample.caret else { exit(5) }
            writes.append(index)
            ranges.append(range)
            views[index].insertText(word, replacementRange: range)
        }
        let index = focused
        let none = NSRange(location: NSNotFound, length: 0)
        return Observation(pid: getpid(), bundle: Bundle.main.bundleIdentifier ?? "",
                           windowNumbers: windows.map { $0.windowNumber }, focused: index,
                           documents: request == .inspect ? views.map { $0.string } : [],
                           count: count, fragment: fragment, lengths: lengths, reads: reads,
                           selection: index.map { views[$0].selectedRange() } ?? none,
                           mark: index.map { views[$0].markedRange() } ?? none,
                           writes: writes, ranges: ranges)
    }

    private func poll() {
        guard FileManager.default.fileExists(atPath: mailbox.directory.path),
              !FileManager.default.fileExists(atPath: mailbox.stop.path) else { exit(0) }
        do {
            if let request = try mailbox.receive(Request.self, at: mailbox.request) {
                try mailbox.send(handle(request), to: mailbox.response)
            }
        } catch { exit(4) }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(3)) { [weak self] in self?.poll() }
    }
}

@main private enum OutsideEditor {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--fixture-directory"), args.indices.contains(flag + 1) else { exit(2) }
        // Backstop if the caller exits unexpectedly, including during launch.
        alarm(45)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let editor = Editor(Mailbox(directory: URL(fileURLWithPath: args[flag + 1], isDirectory: true)))
        app.delegate = editor
        withExtendedLifetime(editor) { app.run() }
    }
}
