import Foundation

// Both binaries know this tiny protocol. Only the test editor can respond.
// No keyboard events, external text or system input services are involved.
enum Sample {
    static let bundle = "org.prose.tests.OutsideEditor"
    static let initial = "🟦 SUN"
    static let caret = NSRange(location: 2, length: 0)
    static let sun = NSRange(location: 3, length: 3)
    static let word = "BLUE"
}

enum Request: Codable, Equatable {
    case inspect, metadata, length, substring(NSRange)
    case reset, focusSecond, selectSun, undo, activateContext
    case insert(String, NSRange, switchOnDelivery: Bool)
}

struct Observation: Codable {
    let pid: Int32
    let bundle: String
    let windowNumbers: [Int]
    let focused: Int?
    let documents: [String]
    let count: Int?
    let fragment: String?
    let lengths: [Int]
    let reads: [Int]
    let selection: NSRange
    let mark: NSRange
    let writes: [Int]
    let ranges: [NSRange]
}

// Private per-process mailbox. One request at a time. Rename complete messages
// into place so even a half-written response can never authorize a dispatch.
struct Mailbox {
    let directory: URL
    var stop: URL { directory.appendingPathComponent("stop") }
    var request: URL { directory.appendingPathComponent("request") }
    var response: URL { directory.appendingPathComponent("response") }

    func send<T: Encodable>(_ value: T, to path: URL) throws {
        try JSONEncoder().encode(value).write(to: path, options: .atomic)
    }
    func receive<T: Decodable>(_ type: T.Type, at path: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let value = try JSONDecoder().decode(type, from: Data(contentsOf: path))
        try FileManager.default.removeItem(at: path)
        return value
    }
}
