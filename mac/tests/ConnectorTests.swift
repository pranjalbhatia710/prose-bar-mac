// Compile with ProseConnector.swift only. All requests are served in memory.
import Foundation

private final class Fixture: URLProtocol {
    static var statuses = [
        #"{"connected":false,"calls":0}"#,
        #"{"connected":true,"calls":7}"#,
        #"{"connected":"true","calls":0}"#,
        #"{"connected":true}"#,
        #"{"connected":true,"calls":-1}"#,
        #"{"connected":true,"calls":1}"# + String(repeating:" ", count:1024)
    ]
    static var replies: [(Int, String)] = [
        (200, #"{"text":"Maybe Friday 🎈","usage":{}}"#),
        (402, #"{"error":"NEVER SHOW THIS"}"#),
        (409, ""), (429, ""), (503, ""), (504, ""), (307, ""),
        (200, "bad JSON"), (200, #"{"text":" "}"#),
        (200, #"{"text":"ok"}"# + String(repeating: " ", count: 192 * 1024))
    ]
    static let fakeKey = "fixture-only.~_123"
    static let valid = #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Maybe Friday 🎈","refusal":null}}]}"#
    static var directReplies: [(Int, String)] = []
    static var didStart: (() -> Void)?
    static var directCalls = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url?.absoluteString == "http://127.0.0.1:8765/status" {
            precondition(request.httpMethod == "GET")
            precondition(request.httpBody == nil && request.httpBodyStream == nil)
            precondition(request.value(forHTTPHeaderField:"Origin") == "http://127.0.0.1:8765")
            precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
            precondition(request.value(forHTTPHeaderField:"Cookie") == nil)
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:"HTTP/1.1",
                                           headerFields:["Content-Type":"application/json"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:Data(Self.statuses.removeFirst().utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 256)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: 256)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let (status, body): (Int, String)
        if request.url?.absoluteString == "https://api.slashy.com/v1/chat/completions" {
            precondition(request.value(forHTTPHeaderField: "Origin") == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.fakeKey)
            precondition(data.range(of: Data(Self.fakeKey.utf8)) == nil)
            let payload = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(Set(payload.keys) == ["model", "stream", "max_tokens", "messages", "references"])
            precondition(payload["model"] as? String == "prose" && payload["stream"] as? Bool == true)
            precondition(payload["references"] as? [[String:String]] == [["text":"Own sample","author":"me"]])
            precondition(payload["max_tokens"] as? Int == 512)
            let messages = payload["messages"] as! [[String: String]]
            precondition(messages.count == 2 && messages[0]["role"] == "system" && messages[1]["role"] == "user")
            let brief = messages[0]["content"]!
            precondition(brief.contains("personal text message") && brief.contains("small, necessary edits"))
            precondition(brief.contains("uncertainty") && !brief.contains("Friday"))
            let input = try! JSONDecoder().decode([String: String].self, from: Data(messages[1]["content"]!.utf8))
            precondition(input == ["draft": "Friday? 🎈"])
            Self.directCalls += 1
            if let started = Self.didStart {
                Self.didStart = nil
                started()
                return // Stay in flight until the caller cancels this session.
            }
            (status, body) = Self.directReplies.removeFirst()
        } else {
            precondition(request.url?.absoluteString == "http://127.0.0.1:8765/rewrite")
            precondition(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8765")
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            let payload = try! JSONDecoder().decode([String:String].self, from: data)
            precondition(payload == ["text":"Friday? 🎈", "app":"messages", "intensity":"light"])
            (status, body) = Self.replies.removeFirst()
        }
        let kind = body.hasPrefix("data:") ? "text/event-stream" : "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":kind])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main enum ConnectorTests {
    @MainActor static func main() async {
        let connector = ProseConnector(fixture: Fixture.self)
        for expected in [ProseConnector.Status.noKey,.configured,.invalid,.invalid,.invalid,.invalid] {
            let actual = await connector.status()
            precondition(actual == expected)
        }
        precondition(Fixture.statuses.isEmpty && Fixture.replies.count == 10)
        print("PASS  Six status checks sent no body, cookies, credentials or rewrite. Invalid and oversized replies rejected.")
        let draft = ApprovedDraft(text: "Friday? 🎈", app: "messages", intensity: "light")
        var firstEvents = 0
        func check(_ item: ApprovedDraft, _ expected: String?, streamCounts: [Int]? = nil) async {
            var counts: [Int] = []
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                connector.send(item, firstText: { firstEvents += 1 }, receivedUTF16: { count in
                    precondition(Thread.isMainThread && count > (counts.last ?? 0))
                    counts.append(count)
                }) { result in
                    precondition(Thread.isMainThread)
                    precondition(counts == (streamCounts ?? (expected == nil ? [15] : [])))
                    switch result {
                    case .success(let value): precondition(expected == nil && value == "Maybe Friday 🎈")
                    case .failure(let error):
                        precondition(expected != nil && error.localizedDescription.contains(expected!))
                        precondition(!error.localizedDescription.contains("NEVER SHOW THIS"))
                        precondition(!error.localizedDescription.contains(Fixture.fakeKey))
                    }
                    done.resume()
                }
            }
        }
        connector.send(draft) { _ in fatalError("Cancelled response delivered") }
        var blocked = false
        connector.send(draft) { result in
            if case .failure(let error) = result { blocked = error.localizedDescription.contains("progress") }
        }
        precondition(blocked)
        connector.cancel()
        for bad in [" ", "\u{1}", String(repeating: "🎈", count: 12_001)] {
            await check(ApprovedDraft(text: bad, app: "email", intensity: "light"), "length")
        }
        for expected in [nil, "balance", "progress", "limited", "configured", "Timed out",
                         "No usable", "No usable", "No usable", "No usable"] {
            await check(draft, expected)
        }
        precondition(Fixture.replies.isEmpty)
        print("Connector checks passed (10 in-memory replies, 3 invalid drafts, busy and cancel).")

        precondition(!connector.hasSessionKey)
        for invalid in ["short", " 12345678", "12345678\r\n", "bad key with spaces", "éabcdefgh",
                        String(repeating: "x", count: 513)] {
            precondition(!connector.setSessionKey(invalid) && !connector.hasSessionKey)
        }
        precondition(connector.setSessionKey(Fixture.fakeKey) && connector.hasSessionKey)
        precondition(!connector.setReferences([Fixture.fakeKey],for:"messages"))
        precondition(!connector.setReferences(Array(repeating:"abc",count:6),for:"messages"))
        precondition(connector.setReferences(["Own sample"],for:"messages"))
        precondition(connector.setReferences(["Never in Messages"],for:"email"))
        precondition(!connector.setSessionKey("invalid key") && connector.hasSessionKey)
        let status = await connector.status()
        precondition(status == .configured && status.label.contains("unverified") && Fixture.directCalls == 0)
        await check(ApprovedDraft(text:"Draft " + Fixture.fakeKey, app:"email", intensity:"light"), "credentials")
        precondition(Fixture.directCalls == 0)

        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            Fixture.didStart = { started.resume() }
            connector.send(draft) { _ in fatalError("In-flight cancelled reply reached review") }
        }
        connector.cancel()
        precondition(connector.hasSessionKey && Fixture.directCalls == 1)

        let good = Fixture.valid
        func changed(_ from: String, _ to: String) -> String {
            good.replacingOccurrences(of: from, with: to)
        }
        let first = "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"Maybe \"},\"finish_reason\":null}]}\n\n"
        let last = "data: {\"choices\":[{\"delta\":{\"content\":\"Friday 🎈\"},\"finish_reason\":\"stop\"}]}\n\n"
        let done = "data: [DONE]\n\n"
        let empty = "data: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\n"
        // "Maybe " occupies six UTF-16 units. The balloon adds two.
        let streams: [(String, String?, [Int])] = [
            (first + ": keep-alive\n\n" + empty + last + done, nil, [6, 15]),
            (first + last + "data: {\"choices\":[],\"usage\":{\"completion_tokens\":3}}\n\n" + done, nil, [6, 15]),
            (first + last + done + first, "No usable", [6, 15]),
            (first + last, "No usable", [6, 15]),
            (first + done, "No usable", [6]),
            (first + "data: {\"error\":{\"message\":\"NEVER SHOW THIS\"}}\n\n", "No usable", [6]),
            (first + last.replacingOccurrences(of: "stop", with: "length"), "No usable", [6])
        ]
        Fixture.directReplies = streams.map { (200, $0.0) }
        for (_, expected, counts) in streams { await check(draft, expected, streamCounts: counts) }
        precondition(firstEvents == streams.count && Fixture.directReplies.isEmpty)
        print("PASS  Streams reported cumulative UTF-16 counts once per nonempty delta. Incomplete and failed streams delivered no rewrite.")

        Fixture.directReplies = [(200, first + last + done)]
        await withCheckedContinuation { (cancelled: CheckedContinuation<Void, Never>) in
            connector.send(draft, receivedUTF16: { count in
                precondition(count == 6)
                connector.cancel()
                cancelled.resume()
            }) { _ in fatalError("Cancelled stream reached review") }
        }
        let cases: [(Int, String, String?)] = [
            (200, good, nil),
            (401, "NEVER SHOW THIS " + Fixture.fakeKey, "session key"),
            (403, "", "session key"),
            (429, "", "limited"),
            (503, "", "Slashy"),
            (307, good, "No usable"),
            (200, "bad JSON", "No usable"),
            (200, #"{"text":"Maybe Friday 🎈"}"#, "No usable"),
            (200, #"{"choices":[]}"#, "No usable"),
            (200, changed("stop", "length"), "No usable"),
            (200, changed("assistant", "user"), "No usable"),
            (200, changed("null", #""refused""#), "No usable"),
            (200, changed(#""refusal":null"#, #""tool_calls":[{}]"#), "No usable"),
            (200, changed("Maybe Friday 🎈", " "), "No usable"),
            (200, changed("Maybe Friday 🎈", Fixture.fakeKey), "No usable"),
            (200, good, nil)
        ]
        Fixture.directReplies = cases.map { ($0.0, $0.1) }
        for (_, _, expected) in cases { await check(draft, expected) }
        let expectedCalls = streams.count + cases.count + 2 // Two cancellations.
        precondition(Fixture.directReplies.isEmpty && Fixture.directCalls == expectedCalls)
        precondition(firstEvents == streams.count)
        print("PASS  Buffered JSON reported only the validated rewrite length. Cancellation suppressed subsequent progress and delivery.")
        precondition(connector.setSessionKey("") && !connector.hasSessionKey)
        Fixture.statuses = [#"{"connected":false,"calls":0}"#]
        let missing = await connector.status()
        precondition(missing == .noKey && Fixture.statuses.isEmpty)
        Fixture.replies = [(200, #"{"text":"Maybe Friday 🎈"}"#)]
        await check(draft, nil)
        precondition(Fixture.replies.isEmpty && Fixture.directCalls == expectedCalls)
        print("PASS  Direct HTTPS fixture, session-only key, status, cancellation, auth, bad replies, no automatic fallback and key removal.")
    }
}
