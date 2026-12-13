import AppKit

// Installed only on the injected connector. Catch every request, including an
// unexpected destination, so no test input can escape to a real server.
private final class APIPathProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        DispatchQueue.main.async { APIPathCheck.receive(self) }
    }
    override func stopLoading() {}
}

@MainActor
enum APIPathCheck {
    private static let source = "Meet Friday."
    private static let safe = #"{"text":"Meet Friday!"}"#
    private static let risky = #"{"text":"Meet Monday."}"#
    private static var pending: APIPathProtocol?
    private static var statuses = 0
    private static var rewrites = 0

    private static func checkMotion() {
        InkDelta.check()
        let base = InkGlide(to:0, at:1)
        let a = InkGlide(to:42, at:1, from:base)
        let b = InkGlide(to:51, at:1.039, from:a)
        check(abs(a.sample(1.039).0-b.sample(1.039).0) < 0.0001, "partial jumped mid-word")
        let c = InkGlide(to:12, at:1.067, from:b)
        check(c.sample(1.067).0 == b.sample(1.067).0 && abs(c.sample(1.2).0-12) < 0.001,
              "shorter recognition got stuck or restarted")
        let caret = NSRect(x:60,y:80,width:0,height:17)
        let bounds = NSRect(x:0,y:0,width:600,height:200)
        let live = InkLine(text:"I might",anchor:caret,visible:bounds,empty:true,previous:nil)
        check(live?.frame.minX == caret.minX && live?.frame.midY == caret.midY,"missed baseline")
        let liveSpeech = String(repeating:"A confirmed time is ",count:12) + "noon on Tuesday."
        let panned = InkLine(text:liveSpeech,anchor:caret,visible:bounds,empty:true,previous:live,followEnd:true)
        check(panned?.frame == live?.frame && panned?.text == liveSpeech &&
              (panned?.pan.end ?? 0) > 0 && (panned?.glide.end ?? 336) <= 306,"lost live tail or moved the caret")
        let back = InkLine(text:"Tuesday",anchor:caret,visible:bounds,empty:true,previous:panned,followEnd:true)
        check(back?.pan.end == 0 && back?.frame == live?.frame,"shorter revision left a scrolled line")
        for value in ["first\nsecond","مرحبا",String(repeating:"z",count:4097)] {
            check(InkLine(text:value,anchor:caret,visible:bounds,empty:false,previous:live,followEnd:true) == nil,
                  "unsupported line evaded the rolling preview guard")
        }
        for value in ["first\nsecond","مرحبا",String(repeating:"coffee ",count:40)] {
            check(InkLine(text:value,anchor:caret,visible:bounds,empty:false,previous:nil) == nil,
                  "unsafe inline layout")
        }
        let sentence = NSRect(x:60,y:80,width:156,height:17)
        let word = NSRect(x:70,y:80,width:23,height:17)
        check(InkTrace(rects:[sentence, word],anchor:caret,visible:bounds)?.stops.first == (10...33),
              "wrong edited word")
        check(InkTrace(rects:[sentence, word.offsetBy(dx:0,dy:17)],anchor:caret,visible:bounds) == nil,
              "trace on another line")
        let motion = ReplyMotion()
        check(motion.position(at: 10) == 0, "pen moved without a reply")
        motion.receive(6, at: 10)
        let partial = motion.position(at: 10.05)
        check(partial > 0 && partial < 6, "no interpolation between packets")
        motion.receive(12, at: 10.05)
        check(abs(motion.position(at: 10.05) - partial) < 0.001, "jump at second packet")
        motion.receive(5, at: 10.08)
        check(motion.position(at: 11) == 12 && motion.energy(at: 11) == 0, "walked during stall")
        motion.reset()
        check(motion.position(at: 11) == 0 && motion.count == 0, "motion survived reset")
        let short = MarkText("I")
        check(short.width > MarkLayout.height && short.width < 75, "one letter should open the logo")
        let wrapped = MarkText("First line\n\nFriday 🎈")
        check(wrapped.text == "First line Friday 🎈", "single-line preview lost words")
        check(MarkText(" \n").width == 30, "empty transcript should be logo only")
        let long = MarkText(String(repeating: "Friday ", count: 80) + "after six")
        check(long.text.hasSuffix("after six") && long.width == MarkLayout.maximum, "long text overflow")
        let screen = NSRect(x:-1024, y:80, width:1024, height:720)
        let anchor = NSRect(x:-8, y:92, width:0, height:16)
        let above = MarkLayout.frame(width: long.width, caret: anchor, visible: screen)
        check(screen.contains(above) && above.minY > anchor.maxY, "failed bottom-right placement")
        let below = MarkLayout.frame(width: short.width, caret: NSRect(x:-900,y:420,width:1,height:17), visible:screen)
        check(below.maxY <= 413 && below.midX < -840, "missed known caret")
        let fallback = MarkLayout.frame(width: short.width, caret:nil, visible:screen)
        check(abs(fallback.midX - screen.midX) <= 0.5, "missed centered fallback")
        let meter = ProseMeter()
        let silence = [0.0, 0.0, 0.0]
        meter.receive(.nan, at: 0)
        meter.receive(0.1, at: 0.1)
        check(meter.levels(at: 0.1) == silence, "noise floor should stay still")
        meter.clear()
        meter.receive(1, at: 1)
        let attack = meter.levels(at: 1)
        check(attack[0] > 0.7 && attack[1] == 0 && attack[2] == 0, "no immediate leading stroke")
        check(meter.levels(at: 1.06)[1] > 0.7 && meter.levels(at: 1.12)[2] > 0.7, "syllable did not propagate")
        check(meter.levels(at: 1.5) == silence, "device stall left the mark active")
        meter.clear()
        check(meter.levels(at: 1.12) == silence, "cancel leaked the last syllable")
        for step in 0...220 {
            let t = Double(step) / 100
            let frame = ProseMark.Frame.writing(t)
            for i in 1...2 {
                check(frame.strokes[i].axis - frame.strokes[i-1].axis > 7.3, "writing strokes touch")
            }
            if t > 0.25 && t <= 1.23 {
                let nib = frame.strokes[1]
                let x = nib.axis + ProseMark.Frame.slope * (50 - nib.bottom)
                guard let tip = frame.ink.currentPoint else { preconditionFailure("missing ink") }
                check(abs(tip.x - x) < 0.001 && abs(tip.y - nib.bottom) < 0.001, "detached nib")
            }
        }
    }

    static func run() {
        checkMotion()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = BarState(pasteboard: board, api: ProseConnector(fixture: APIPathProtocol.self))
        var hides = 0
        model.hidePanel = { hides += 1 }
        board.clearContents()
        check(board.setString("UNCHANGED", forType: .string), "private clipboard setup")
        let initial = board.changeCount
        func untouched() {
            check(hides == 0 && board.changeCount == initial, "unexpected copy or hide")
        }

        model.capture = { nil }
        model.begin(typing: true, compact: true)
        model.update("Friday 🎈")
        check(model.inlineTyping && model.showsMark && model.markWidth >= 144, "missing compact text field")
        check(!model.canUse && model.stage == .review, "typing bypassed review")
        model.reviewAPI()
        check(model.stage == .review && model.approved == nil, "typed draft sent before review")
        model.prepareCopy()?()
        check(!model.inlineTyping && !model.showsMark && model.original == "Friday 🎈", "first Return did not open review")
        untouched()
        model.reset()

        func approve() {
            let before = rewrites, previews = statuses
            model.stage = .review
            model.channel = .messages
            model.update(source)
            model.reviewAPI()
            check(model.stage == .confirm && model.approved?.text == source, "preview")
            Task { await model.refreshConnector() }
            wait("configured preview") { model.connectorStatus == .configured }
            check(statuses == previews + 1 && rewrites == before, "preview sent a draft")
            check(model.writingStarted == nil, "writing appeared before approval")
            model.sendApproved()
            model.sendApproved()
            wait("approved rewrite") { pending != nil }
            check(rewrites == before + 1 && model.stage == .sending, "duplicate submission")
            check(model.writingStarted != nil, "manual request missing writing state")
        }

        approve()
        finish(safe)
        wait("manual review") { model.stage == .review }
        check(model.writingStarted == nil, "writing persisted after reply")
        check(model.replyMotion.count == 0, "motion persisted into review")
        check(model.original == source && model.fromAPI && model.proposal == "Meet Friday!" &&
              model.canUse && model.approved == nil && rewrites == 1, "manual review result")
        untouched()
        print("PASS  Manual preview sent no draft. Two approvals produced one reviewed reply.")

        model.reset()
        approve()
        let local = model.proposal
        finish(#"{"error":"DO NOT DISPLAY"}"#, status: 429)
        wait("manual error") { model.stage == .review }
        check(model.writingStarted == nil, "writing persisted after failure")
        check(!model.fromAPI && model.original == source && model.proposal == local &&
              model.approved == nil && !model.message.isEmpty && !model.message.contains("DO NOT DISPLAY"),
              "error changed the draft or exposed a raw response")
        untouched()
        print("PASS  Rate limit returned to review with the local draft intact.")

        // Finish HTTP on the main actor, then cancel before yielding to the
        // connector's main-actor continuation. Calling the URLProtocol client
        // after stopLoading would violate the transport's cancellation contract.
        model.reset()
        approve()
        finish(risky)
        model.cancelAPI()
        check(model.writingStarted == nil, "writing persisted after cancellation")
        check(model.replyMotion.count == 0, "motion persisted after cancellation")
        check(model.stage == .review && model.approved == nil, "cancel did not restore review")
        approve() // Same text and channel as the cancelled request.
        check(!model.fromAPI && model.warning.isEmpty, "late reply survived cancellation")
        finish(risky)
        model.reset()
        check(model.stage == .idle && model.original.isEmpty && model.approved == nil, "reset")
        approve()
        check(!model.fromAPI && model.warning.isEmpty, "late reply survived reset")
        finish(safe)
        wait("fresh reply") { model.stage == .review }
        check(model.fromAPI && model.canUse && model.proposal == "Meet Friday!" && rewrites == 5,
              "cancelled response replaced the fresh reply")
        untouched()
        print("PASS  Cancel and reset discarded queued replies. Reusing the draft worked.")

        func dictate() {
            let before = rewrites
            model.reset()
            model.channel = .messages
            model.useAPIForSpeech = true
            model.stage = .finishing
            model.finishedSpeech(source, issue: nil, explicitlyStopped: true)
            check(model.writingStarted == nil, "writing appeared during the connection check")
            wait("hands-free rewrite") { pending != nil }
            check(model.writingStarted != nil, "automatic request missing writing state")
            check(rewrites == before + 1 && model.stage == .sending, "hands-free submission")
            untouched()
        }
        dictate()
        finish(risky)
        wait("blocked review") { model.stage == .review }
        check(!model.warning.isEmpty && !model.canUse && model.original == source,
              "Friday to Monday was not blocked")
        untouched()
        dictate()
        finish(safe)
        wait("approval preview") { model.preview != nil }
        untouched()
        guard let preview = model.preview else { preconditionFailure("missing preview") }
        let later = InkPreview(version:preview.version &+ 1,before:source,after:"Wrong",
                               anchor:nil)
        model.previewRevealed(later)
        check(!model.canUse && model.prepareCopy() == nil, "shortcut accepted an unseen edit")
        model.acceptPreview(preview)
        untouched()
        model.previewRevealed(preview)
        model.acceptPreview(later)
        untouched()
        model.acceptPreview(preview)
        model.acceptPreview(preview)
        check(hides == 1 && board.string(forType: .string) == "Meet Friday!" &&
              rewrites == 7 && pending == nil, "hands-free transfer")
        print("PASS  Monday blocked. Friday waited for approval and copied only once.")

        let view = NSTextView(frame:NSRect(x:0,y:0,width:300,height:60))
        let editor = NSPanel(contentRect:view.frame,styleMask:[.titled,.nonactivatingPanel],
                             backing:.buffered,defer:false)
        editor.alphaValue = 0
        editor.isReleasedWhenClosed = false
        editor.contentView = view
        editor.makeKeyAndOrderFront(nil)
        defer { editor.orderOut(nil) }
        let field = NativeEditor(view)
        model.capture = { Insertion(field) }
        for moved in [false,true] {
            model.reset()
            hides = 0
            view.string = "RED SUN"
            view.setSelectedRange(NSRange(location:4,length:0))
            check(editor.makeFirstResponder(view),"editor focus")
            board.clearContents()
            check(board.setString("private",forType:.string),"private board")
            model.begin(typing:true)
            check(model.destination != nil,"target before request")
            model.channel = .messages
            model.stage = .finishing
            model.finishedSpeech(source,issue:nil,explicitlyStopped:true)
            wait("pending API response") { pending != nil }
            if moved { view.setSelectedRange(NSRange(location:4,length:3)) }
            finish(safe)
            wait("pending approval") { model.preview != nil }
            check(hides == 0 && view.string == "RED SUN" && board.string(forType:.string) == "private",
                  "late answer transferred before approval")
            guard let item = model.preview else { preconditionFailure("missing pending edit") }
            model.previewRevealed(item)
            model.prepareCopy()?()
            wait("delivery") { hides == 1 }
            check(view.string == (moved ? "RED SUN" : "RED Meet Friday!SUN"),"bad API insertion")
            check(board.string(forType:.string) == (moved ? "Meet Friday!" : "private"),"bad API fallback")
        }
        print("PASS  Approval inserted at a stable caret. Selecting SUN first allowed copy only after approval.")
    }

    fileprivate static func receive(_ transport: APIPathProtocol) {
        let request = transport.request
        let origin = "http://127.0.0.1:8765"
        check(request.value(forHTTPHeaderField: "Origin") == origin &&
              request.value(forHTTPHeaderField: "Authorization") == nil &&
              request.value(forHTTPHeaderField: "Cookie") == nil, "unexpected credentials or origin")
        if request.url?.absoluteString == origin + "/status" {
            check(request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil,
                  "status payload")
            statuses += 1
            reply(transport, #"{"connected":true,"calls":0}"#, status: 200)
            return
        }
        check(request.url?.absoluteString == origin + "/rewrite" && request.httpMethod == "POST" &&
              pending == nil, "unexpected or overlapping request")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 256)
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes, maxLength: 256)
                if n <= 0 { break }
                data.append(contentsOf: bytes.prefix(n))
            }
        }
        let payload = try? JSONDecoder().decode([String:String].self, from: data)
        check(payload == ["text": source, "app": "messages", "intensity": "standard"], "rewrite payload")
        rewrites += 1
        pending = transport
    }

    private static func finish(_ body: String, status: Int = 200) {
        guard let transport = pending else { fail("no pending rewrite") }
        pending = nil
        reply(transport, body, status: status)
    }

    private static func reply(_ transport: APIPathProtocol, _ body: String, status: Int) {
        guard let url = transport.request.url, let client = transport.client,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type":"application/json"]) else { fail("fixture transport") }
        client.urlProtocol(transport, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(transport, didLoad: Data(body.utf8))
        client.urlProtocolDidFinishLoading(transport)
    }

    private static func wait(_ label: String, until ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !ready() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(ready(), "timeout waiting for \(label)")
    }
    private static func check(_ passed: Bool, _ reason: String) {
        if !passed { fail(reason) }
    }
    private static func fail(_ reason: String) -> Never {
        print("FAIL  Prose API path —", reason)
        exit(1)
    }
}
