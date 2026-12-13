import AppKit
import Foundation

/// One run, updated on the same queue as its callbacks. Never retains text.
struct DictationMetrics {
    private var startTime, partialTime, stopTime, finalTime: TimeInterval?
    private var requestTime, firstTime, lastTime: TimeInterval?
    private var readyTime, deliveryTime: TimeInterval?
    private var deliveryName: String?

    mutating func ready() {
        if readyTime == nil, finalTime != nil { readyTime = Self.now }
    }

    mutating func delivered(inserted:Bool) {
        guard deliveryTime == nil, finalTime != nil else { return }
        deliveryTime = Self.now
        deliveryName = inserted ? "confirmed insertion" : "copy"
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // Report what the user waited for, including validation of live words.
    // Insertion is separate because it can require an approval gesture.
    struct ResultTime:Encodable {
        let finalMs:Int
        let readyMs:Int
        let insertionMs:Int?
    }
    var resultTime:ResultTime? {
        guard let stopTime, let finalTime, let readyTime,
              readyTime >= finalTime, finalTime >= stopTime else { return nil }
        func ms(_ event:TimeInterval) -> Int { Int(((event-stopTime)*1000).rounded()) }
        return ResultTime(finalMs:ms(finalTime),readyMs:ms(readyTime),
                          insertionMs:deliveryName == "confirmed insertion" ? deliveryTime.map(ms) : nil)
    }

    mutating func begin() {
        self = Self()
        startTime = Self.now
    }

    mutating func partial() {
        guard startTime != nil, partialTime == nil, finalTime == nil else { return }
        partialTime = Self.now
    }

    mutating func stop() {
        guard startTime != nil, stopTime == nil else { return }
        stopTime = Self.now
    }

    mutating func final() {
        guard startTime != nil, finalTime == nil else { return }
        finalTime = Self.now
    }

    mutating func request() {
        requestTime = Self.now
        firstTime = nil
        lastTime = nil
    }

    mutating func firstToken() {
        guard requestTime != nil, firstTime == nil, lastTime == nil else { return }
        firstTime = Self.now
    }

    mutating func completed() {
        guard requestTime != nil, lastTime == nil else { return }
        lastTime = Self.now
    }

    var summary: String {
        var lines = [String]()
        func add(_ label: String, _ from: TimeInterval?, _ to: TimeInterval?) {
            guard let from, let to, to >= from else { return }
            lines.append("\(label)  \(Int(((to - from) * 1000).rounded())) ms")
        }
        add("Start → first partial", startTime, partialTime)
        add("Stop → final", stopTime, finalTime)
        add("Send → first text", requestTime, firstTime)
        add("Send → complete reply", requestTime, lastTime)
        add("Stop → complete reply", stopTime, lastTime)
        add("Stop → ready", stopTime, readyTime)
        if let deliveryName {
            add("Stop → " + deliveryName + " (includes review)", stopTime, deliveryTime)
        }
        return lines.isEmpty ? "No timings yet." : lines.joined(separator: "\n")
    }

    // Preserve internal apostrophes (we'll ≠ well), ignoring surrounding quotes.
    static func words(_ text: String) -> [String]? {
        guard text.utf8.count <= 8192 else { return nil }
        var tokens = [String]()
        var word = ""
        var apostrophe = false
        for ch in text.lowercased() {
            if (ch == "'" || ch == "’" || ch == "‘") && !word.isEmpty && !apostrophe {
                apostrophe = true
            } else if ch.isLetter || ch.isNumber {
                if apostrophe { word.append("'") }
                word.append(ch)
                apostrophe = false
            } else if !word.isEmpty {
                tokens.append(word)
                word = ""
                apostrophe = false
            }
        }
        if !word.isEmpty { tokens.append(word) }
        return tokens.count <= 256 ? tokens : nil
    }

    /// Word edit distance divided by reference length. Insertions can push it above 1.
    /// Returns nil for an empty reference or either sample over 8 KiB or 256 words.
    static func wordErrorRate(reference: String, transcript: String) -> Double? {
        guard let expected = words(reference), !expected.isEmpty,
              let heard = words(transcript) else { return nil }
        var row = Array(0...heard.count)
        for (i, word) in expected.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in heard.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (word == other ? 0 : 1))
                diagonal = above
            }
        }
        return Double(row[heard.count]) / Double(expected.count)
    }

    static func selfTest() {
        precondition(wordErrorRate(reference: "‘We’ll’ meet, FRIDAY!", transcript: "we'll meet friday") == 0)
        precondition(wordErrorRate(reference: "We'll meet", transcript: "Well meet") == 0.5)
        precondition(wordErrorRate(reference: "Blue", transcript: "blue red green") == 2)
        precondition(wordErrorRate(reference: "red blue", transcript: "") == 1)
        precondition(wordErrorRate(reference: "...", transcript: "red") == nil)
        precondition(wordErrorRate(reference: "red", transcript: String(repeating: "x ", count: 257)) == nil)
        precondition(wordErrorRate(reference: String(repeating: "x", count: 8193), transcript: "") == nil)

        var run = Self()
        run.begin()
        run.partial()
        let firstPartial = run.partialTime
        run.partial()
        run.stop()
        run.final()
        run.request()
        run.firstToken()
        let firstToken = run.firstTime
        run.firstToken()
        run.completed()
        precondition(run.partialTime == firstPartial && run.firstTime == firstToken)
        precondition(run.summary.split(separator: "\n").count == 5)
        run.request()
        precondition(run.firstTime == nil && run.lastTime == nil)
        run.begin()
        precondition(run.summary == "No timings yet.")
        run.stopTime = 1
        run.finalTime = 1.125
        run.requestTime = 1.25
        run.lastTime = 1.75
        precondition(run.summary == "Stop → final  125 ms\nSend → complete reply  500 ms\nStop → complete reply  750 ms")
        run.firstTime = 1.375
        precondition(run.summary.contains("Send → first text  125 ms"))
    }
}

@MainActor
extension DictationMetrics {
    func present(transcript: String?) {
        NSApp.activate()
        let dialog = NSAlert()
        dialog.messageText = "Dictation timings"
        dialog.informativeText = summary + "\n\nMeasured on this Mac as results arrive. Prose doesn’t save these timings."
        guard let transcript, Self.words(transcript) != nil else {
            if transcript != nil {
                dialog.informativeText += "\n\nThis transcript exceeds the comparison limit of 256 words or 8 KiB."
            }
            dialog.addButton(withTitle: "Close")
            dialog.runModal()
            return
        }

        dialog.informativeText += "\n\nTo check the word error rate, type what you said. Prose compares it with the transcript on this Mac and doesn’t save the reference or score."
        let reference = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        reference.placeholderString = "What you said (up to 256 words)"
        reference.setAccessibilityLabel("Reference for word error rate")
        dialog.accessoryView = reference
        dialog.addButton(withTitle: "Compare")
        dialog.addButton(withTitle: "Close").keyEquivalent = "\u{1b}"
        dialog.window.initialFirstResponder = reference
        defer { reference.stringValue = "" }
        guard dialog.runModal() == .alertFirstButtonReturn else { return }

        let result = NSAlert()
        if let rate = Self.wordErrorRate(reference: reference.stringValue, transcript: transcript) {
            result.messageText = String(format: "Word error rate: %.1f%%", rate * 100)
            result.informativeText = "Lower is better. Each missing, extra or changed word counts as one error. Extra words can push the rate above 100%."
        } else {
            result.messageText = "Couldn’t compare the reference"
            result.informativeText = "Use 1 to 256 words and at most 8 KiB of text."
        }
        result.addButton(withTitle: "Close")
        result.runModal()
    }
}
