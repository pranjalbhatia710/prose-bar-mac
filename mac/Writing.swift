import AppKit
import Combine
import JavaScriptCore

// The HTML and the native panel run the same checked-in JavaScript rules.
// Only the bundled script is evaluated. Drafts cross the bridge as typed values.
final class LocalRules {
    private let context: JSContext?
    init() {
        context = JSContext()
        guard let file = Bundle.main.url(forResource: "rules", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8) else { return }
        context?.evaluateScript(script)
    }
    func previewPauses(_ line:String, channel:String) -> String {
        guard line.utf16.count <= 3000, let fn = context?.objectForKeyedSubscript("previewPauses"),
              !fn.isUndefined, let result = fn.call(withArguments:[line,channel]), result.isString,
              let text = result.toString(), !text.isEmpty else { return line }
        return text
    }
    func review(_ source: String, channel: String, proposal: String?, voice:[String] = []) -> (String, String) {
        guard let bridge = context?.objectForKeyedSubscript("reviewDraft"),
              !bridge.isUndefined,
              let value = bridge.call(withArguments: [source, channel, proposal as Any? ?? NSNull(),voice]),
              let record = value.toDictionary() as? [String:String],
              let text = record["text"], let warning = record["warning"]
        else { return (source, "The local checker is unavailable. Use the original.") }
        return (text, warning)
    }
}

enum Channel: String, CaseIterable {
    case messages, slack, email, social
    var label: String {
        switch self {
        case .messages: return "Messages"
        case .slack: return "Work chat"
        case .email: return "Email"
        case .social: return "Social"
        }
    }
    init(bundle: String?) {
        let id = (bundle ?? "").lowercased()
        if ["mail","outlook","spark"].contains(where: id.contains) { self = .email }
        else if ["slack","teams","discord"].contains(where: id.contains) { self = .slack }
        else { self = .messages }
    }
}

@MainActor final class BarState: ObservableObject {
    enum Stage { case idle, check, requesting, listening, finishing, review, confirm, sending }
    @Published var stage = Stage.idle {
        didSet {
            guard stage != oldValue else { return }
            if oldValue == .listening { meter.clear() }
            if oldValue == .sending {
                writingStarted = nil
                replyMotion.reset()
            }
            editVersion &+= 1
            resized?()
        }
    }
    @Published var channel = Channel.messages { didSet { editVersion &+= 1; refreshVoice() } }
    @Published var original = "" {
        didSet {
            editVersion &+= 1
            if (recording || inlineTyping) && original != oldValue { resized?() }
        }
    }
    @Published var proposal = "" { didSet { editVersion &+= 1 } }
    @Published var fromAPI = false
    @Published var warning = "" { didSet { editVersion &+= 1 } }
    @Published var message = ""
    let meter = ProseMeter()
    let replyMotion = ReplyMotion()
    @Published private(set) var writingStarted: TimeInterval?
    @Published var elapsed = 0
    @Published var availableShortcut = true
    @Published var panelIsKey = false
    @Published var returnHeld = false
    @Published private(set) var connectorStatus = ProseConnector.Status.checking
    private let testPasteboard: NSPasteboard?
    init(pasteboard: NSPasteboard? = nil, api: ProseConnector = ProseConnector()) {
        testPasteboard = pasteboard
        self.api = api
    }
    @Published var useAPIForSpeech = false
    @Published var reviewFirst = false
    @Published var modernSpeech = false
    @Published var streaming = false
    @Published var verbatim = false
    func setEngine(streaming:Bool, modern:Bool = false) {
        self.streaming = streaming
        self.modernSpeech = !streaming && modern
        UserDefaults.standard.set(streaming,forKey:"StreamLocalSpeech")
        UserDefaults.standard.set(self.modernSpeech,forKey:"ModernSpeech")
        if !streaming { SpeechModel.shared.unload() }
    }
    func setVerbatim(_ on:Bool) {
        verbatim = on
        UserDefaults.standard.set(on,forKey:"TypeWhatISay")
        if on {
            reviewFirst = false
            useAPIForSpeech = false
            UserDefaults.standard.set(false,forKey:"ReviewDictation")
            UserDefaults.standard.set(false,forKey:"EditDictationWithProse")
        }
    }
    @Published private(set) var sessionKeyActive = false
    private(set) var workspaceKey = false
    private var voices = VoiceBook()
    @Published private(set) var appName = "Prose Pad"
    @Published private(set) var voiceCard = VoiceCard()
    private var appID = "local.fieldnotes.inputmethod.ProseBar"
    private var countedVoice = Set<String>()
    var openVoice: (() -> Void)?
    var hasLinkedSamples: Bool {
        workspaceKey && Self.sampleOwner(appID,channel) && !ProseAccount.examples(channel.rawValue).isEmpty
    }
    static func sampleOwner(_ id:String, _ channel:Channel) -> Bool {
        ["messages":"com.apple.MobileSMS","email":"com.apple.mail",
         "slack":"com.tinyspeck.slackmacgap","social":"com.atebits.Tweetie2"][channel.rawValue] == id
    }
    var sampleCount: Int { api.referenceCount(for:channel.rawValue) }
    func chooseApp(_ id:String, name:String) {
        appID = id
        appName = name
        channel = Channel(bundle:id)
    }
    func editVocabulary() { Vocabulary.present(for:appID,name:appName) }
    private func refreshVoice() {
        voiceCard = voices.load(appID,channel)
        api.setHints(voiceCard.shareStyle ? voiceCard.tokens : [])
        for c in Channel.allCases {
            let use = workspaceKey && c == channel && voiceCard.examples && Self.sampleOwner(appID,c)
            _ = api.setReferences(use ? ProseAccount.examples(c.rawValue) : [], for:c.rawValue)
        }
    }
    func saveVoice(_ value:VoiceCard) {
        guard voices.save(value,appID,channel) else {
            message = "Could not save this app’s preferences."
            return
        }
        refreshVoice()
        if stage == .review {
            if !fromAPI { regenerate() }
            message = "Saved for \(appName) · \(channel.label)."
        }
    }
    func loadAccount() {
        if #available(macOS 26.0,*) { modernSpeech = UserDefaults.standard.bool(forKey:"ModernSpeech") }
        streaming = UserDefaults.standard.bool(forKey:"StreamLocalSpeech")
        SpeechModel.shared.configure(precision:streaming && UserDefaults.standard.bool(forKey:"ProsePrecision"))
        verbatim = UserDefaults.standard.bool(forKey:"TypeWhatISay")
        reviewFirst = UserDefaults.standard.bool(forKey:"ReviewDictation")
        voices = VoiceBook(root:ProseAccount.folder.appendingPathComponent("Voices",isDirectory:true))
        guard ProseAccount.load(into:api,includeSamples:false) else { return }
        sessionKeyActive = true
        workspaceKey = true
        useAPIForSpeech = !verbatim && UserDefaults.standard.bool(forKey:"ProseSetupComplete")
            && UserDefaults.standard.bool(forKey:"EditDictationWithProse")
    }
    @Published private(set) var destination: Insertion?
    private var fromPad = false
    // Preserve the live reading only for this local comparison. It must
    // never become the text we insert, a reference, or a learned example.
    private var liveComparison:String?
    var padTranscript:InkPreview? {
        guard fromPad, hasRawSpeech, stage == .review, !copiedAndHidden, !inTransfer,
              !decidingDelivery, !inlineTyping, !fromAPI, warning.isEmpty, hasText,
              destination?.emptyField == true, proposal.utf8.elementsEqual(original.utf8),
              liveComparison != nil || reviewFirst else { return nil }
        return InkPreview(version:editVersion,before:liveComparison ?? original,after:proposal,anchor:nil)
    }
    private var slowStart = false
    private var capturedCaret: NSRect?
    private var lostCaret = false
    @Published var ink: InkLine?
    var showInk: ((Insertion, InkLine, String, String) -> Void)?
    // Do not move the provisional text into a new field. Refresh only the
    // original ticket, coalesced independently of microphone packets and paint.
    private func watchAnchor(_ run: Int) {
        guard let ticket = destination, capturedCaret != nil, ticket.atEnd, availableShortcut else { return }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) { [weak self, weak ticket] in
            guard let self, let ticket, self.generation == run, self.destination === ticket,
                  self.recording || (self.stage == .sending && self.automaticRequest) else { return }
            let rect = ticket.validatedCaretRect()
            guard self.generation == run, self.destination === ticket,
                  self.recording || (self.stage == .sending && self.automaticRequest) else { return }
            if self.capturedCaret != rect {
                self.capturedCaret = rect
                if rect == nil {
                    // A briefly lost field must not regain insertion rights if
                    // its token, caret and text later happen to match again.
                    self.lostCaret = true
                    self.destination = nil
                }
                self.resized?()
            }
            if rect != nil { self.watchAnchor(run) }
        }
    }
    var markCaret: NSRect? {
        guard stage != .requesting, recording || (stage == .sending && automaticRequest),
              destination?.hasCurrentAnchor == true else { return nil }
        return capturedCaret
    }
    var markText: MarkText {
        if stage == .requesting { return MarkText("Starting…") }
        let stale = lostCaret || (capturedCaret != nil && destination?.hasCurrentAnchor != true)
        if stage == .listening && original.isEmpty && !stale { return MarkText("Listening") }
        return MarkText(stage == .idle || (stale && (recording || automaticRequest)) ? "" : original)
    }
    @Published private(set) var inlineTyping = false
    var typeInMark: (() -> Void)?
    var showsMark: Bool { stage == .idle || recording || stage == .sending || decidingDelivery || inlineTyping }
    var markWidth: CGFloat { inlineTyping ? max(144, markText.width) : markText.width }
    func reviewInline() {
        guard inlineTyping, stage == .review, hasText else { return }
        inlineTyping = false
        resized?()
    }
    @Published private(set) var inTransfer = false
    @Published private(set) var automaticRequest = false
    var capture: () -> Insertion? = { nil }
    var receipt: ((String) -> Void)?
    private var editVersion: UInt64 = 0
    private var requestedFinish = false
    var openSettings: (() -> Void)?

    func configureKey(_ entry: String) -> Bool {
        guard !recording, stage != .sending, stage != .confirm, !inTransfer,
              api.setSessionKey(entry) else { return false }
        sessionKeyActive = api.hasSessionKey
        workspaceKey = false
        for profile in Channel.allCases { _ = api.setReferences([], for:profile.rawValue) }
        useAPIForSpeech = false
        return true
    }
    private struct Review {
        let original, proposal, warning: String
        let channel: Channel
        let fromAPI: Bool
    }
    @Published private var previous: Review?
    var canUndo: Bool { previous != nil }
    private func remember() {
        previous = Review(original: original, proposal: proposal, warning: warning, channel: channel, fromAPI: fromAPI)
    }
    @Published private(set) var approved: ApprovedDraft?
    private let rules = LocalRules()
    lazy var liveCheck = LiveCheck()
    func openLiveCheck() {
        guard canBegin else { return }
        reset()
        liveCheck.streaming = streaming
        liveCheck.modern = modernSpeech
        stage = .check
    }
    func detachDestination() {
        destination = nil
        capturedCaret = nil
    }
    private let mic = SpeechInput()
    private var metrics = DictationMetrics()
    var resultTime:DictationMetrics.ResultTime? { metrics.resultTime }
    var fixtureTiming:StreamingSpeech.FinalTrace? { mic.fixtureTiming }
    private var hasRawSpeech = false
    private var preserveSpeechCorrections = false
    func showTiming() {
        metrics.present(transcript:hasRawSpeech && hasText ? original : nil)
    }
    func panelTookFocus() {
        panelIsKey = true
        if destination?.availableDuringReview == false { destination = nil }
    }
    var pausePreview: String? {
        guard stage == .review, hasText, !fromAPI, !returnHeld, !inTransfer, warning.isEmpty else { return nil }
        let text = rules.previewPauses(original,channel:channel.rawValue)
        return text == original || text == proposal ? nil : text
    }
    func previewPauses() {
        guard let draft = pausePreview else { return }
        remember()
        (proposal,warning) = rules.review(original,channel:channel.rawValue,proposal:draft)
        message = "Local preview. Check the words removed before using it."
    }
    private let api: ProseConnector
    private var timer: Timer?
    private var generation = 0
    // Only a successful Copy lets the next dictation start over. A draft
    // hidden with Escape must still come back, even after a failed copy.
    @Published private(set) var copiedAndHidden = false
    var resized: (() -> Void)?
    var hidePanel: (() -> Void)?
    var hasText: Bool { !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canUse: Bool {
        if let item = preview, item.showingLive || item.version != revealedVersion { return false }
        return stage == .review && !inlineTyping && !returnHeld && !inTransfer && !copiedAndHidden && hasText && warning.isEmpty && !proposal.isEmpty
    }
    var recording: Bool { stage == .requesting || stage == .listening || stage == .finishing }

    func reset() {
        generation += 1
        pendingPreview = nil
        inlineTyping = false
        requestedFinish = false
        automaticRequest = false
        destination = nil
        capturedCaret = nil
        lostCaret = false
        ink = nil
        hasRawSpeech = false
        preserveSpeechCorrections = false
        countedVoice.removeAll()
        fromPad = false
        liveComparison = nil
        slowStart = false
        copiedAndHidden = false
        timer?.invalidate()
        timer = nil
        if stage == .check { liveCheck.cancel() }
        mic.cancel()
        api.cancel()
        approved = nil
        previous = nil
        original = ""
        proposal = ""
        fromAPI = false
        warning = ""
        message = ""
        meter.clear()
        elapsed = 0
        stage = .idle
    }

    func hide() {
        reset()
        hidePanel?()
    }

    func closePadSession() {
        // A completed take can still be available through Show Prose.
        // Discard only this window's draft, including any pending rewrite.
        if fromPad { hide() }
    }

    func begin(typing: Bool = false, compact: Bool = false,
               fixture: ((StreamingSpeech.Audio.Continuation)->Void)? = nil) {
        guard canBegin else { return }
        let pad = ProsePad.shared
        let ownsPad = pad.state === self && pad.window?.isKeyWindow == true
        guard !ownsPad || pad.preview == nil else { return }
        reset()
        if !typing && fixture == nil && streaming && !SpeechModel.shared.precision {
            // Never silently expand a previous streaming-only download or
            // insert that engine's partial text as a finished transcript.
            message = "Open Set up Prose to download the final speech model or choose Apple Speech."
            stage = .review
            return
        }
        let host = NSWorkspace.shared.frontmostApplication
        chooseApp(host?.bundleIdentifier ?? "unknown",name:host?.localizedName ?? "This app")
        let request = generation
        let ticket = capture()
        guard request == generation, stage == .idle else { return }
        destination = ticket
        fromPad = ownsPad
        if typing {
            metrics = DictationMetrics()
            inlineTyping = compact
            stage = .review
            return
        }
        if ownsPad {
            chooseApp("local.fieldnotes.inputmethod.ProseBar",name:"Prose Pad")
            channel = pad.style
            pad.beginListening()
        }
        // Only measure the original ticket. The geometry is a placement hint,
        // never permission to insert and never polled from a drawing callback.
        let anchor = ticket?.validatedCaretRect()
        guard request == generation, stage == .idle, destination === ticket else { return }
        capturedCaret = anchor
        metrics.begin()
        stage = .requesting
        let run = generation
        watchAnchor(run)
        // Stop even when a permission prompt or input device never responds.
        let started = ProcessInfo.processInfo.systemUptime
        let clock = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == run, self.recording else { return }
                self.elapsed = Int(ProcessInfo.processInfo.systemUptime - started)
                if self.elapsed >= 55 { self.finish(explicit:false) }
            }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        mic.start(vocabulary:streaming ? [] : Vocabulary.load(for:appID), modern:modernSpeech,
                  streaming:streaming, fixture:fixture, partial: { [weak self] words in
            guard let self, self.generation == run, self.recording else { return }
            if !words.isEmpty { self.metrics.partial() }
            self.original = words
        }, level: { [weak self] value in
            guard let self, self.generation == run,
                  self.stage == .requesting || self.stage == .listening else { return }
            self.meter.receive(value)
            if self.stage == .requesting {
                self.slowStart = ProcessInfo.processInfo.systemUptime - started > 0.65
                self.stage = .listening
            }
        }, completion: { [weak self] words, issue in
            guard let self, self.generation == run else { return }
            self.timer?.invalidate()
            self.timer = nil
            let late = self.slowStart && !words.isEmpty
            let delay = late ? "The microphone started late. Check the first words before continuing." : nil
            self.finishedSpeech(words, issue:issue ?? delay, explicitlyStopped:self.requestedFinish)
        })
    }
    func finish(explicit:Bool = true) {
        guard stage == .listening || stage == .requesting else { return }
        requestedFinish = explicit && stage == .listening
        metrics.stop()
        timer?.invalidate()
        timer = nil
        stage = .finishing
        mic.finish()
    }

    // Only a deliberate stop may deliver a draft. A partial result, interrupted
    // microphone or timeout leaves the text visible for correction.
    func finishedSpeech(_ words:String, issue:String?, explicitlyStopped:Bool) {
        guard recording else { return }
        let live = original
        let disagreement = issue == nil ? SpeechAgreement.review(preview:live,final:words) : nil
        if fromPad, disagreement != nil { liveComparison = original }
        if issue == nil { metrics.final(); hasRawSpeech = true }
        preserveSpeechCorrections = verbatim || disagreement != nil
        original = words
        if let disagreement {
            proposal = words
            warning = ""
            fromAPI = false
            message = disagreement
            // Keep a disagreement beside its original caret. The partial
            // is evidence for a difference, never an insertion candidate.
            if !fromPad, !lostCaret, destination == nil ||
                (capturedCaret != nil && destination?.hasCurrentAnchor == true) {
                decidingDelivery = true
                stage = .review
                revealedAt = nil
                revealedVersion = nil
                pendingPreview = InkPreview(version:editVersion,before:live,after:words,
                                            anchor:capturedCaret,transcriptWarning:disagreement)
                decidingDelivery = false
                resized?()
            } else {
                stage = .review
            }
            metrics.ready()
            return
        }
        // Dictation only. Never wait for style rules or a remote rewrite here.
        if verbatim {
            proposal = words
            fromAPI = false
            warning = ""
            guard explicitlyStopped, issue == nil, hasText else {
                message = issue ?? "Check the last words before using this draft."
                stage = .review
                return
            }
            message = ""
            reviewOrDeliver(automatic:true) {}
            return
        }
        regenerate()
        message = issue ?? ""
        guard explicitlyStopped, issue == nil, hasText else {
            if message.isEmpty { message = "Check the last words before using this draft." }
            stage = .review
            return
        }
        if useAPIForSpeech {
            guard canRequest else { stage = .review; return }
            let input = ApprovedDraft(text:words,app:channel.rawValue,intensity:"standard")
            approved = input
            automaticRequest = true
            stage = .sending
            let run = generation
            Task { [weak self] in
                guard let self, self.generation == run, self.stage == .sending else { return }
                let status = await self.api.status()
                guard self.generation == run, self.stage == .sending, self.approved == input else { return }
                guard status == .configured else {
                    self.message = status.label
                    self.approved = nil
                    self.automaticRequest = false
                    self.stage = .review
                    return
                }
                self.dispatch(input, automatic:true)
            }
        } else {
            reviewOrDeliver(automatic: true) {}
        }
    }
    func update(_ text: String) {
        guard stage == .review, text != original else { return }
        if previous == nil || fromAPI { remember() }
        hasRawSpeech = false
        original = text
        if preserveSpeechCorrections {
            proposal = text
            fromAPI = false
            warning = ""
            message = "Using your corrected words."
            return
        }
        regenerate()
    }
    func regenerate() {
        preserveSpeechCorrections = false
        message = ""
        fromAPI = false
        let style = fromPad && voiceCard.styles.allSatisfy({ $0 == 0 }) ? channel.practiceStyle : voiceCard.tokens
        (proposal, warning) = rules.review(original, channel: channel.rawValue, proposal: nil,voice:style)
    }
    func keep() {
        let scope = appID + "/" + channel.rawValue
        if stage == .review, warning.isEmpty, original != proposal, !countedVoice.contains(scope) {
            var learned = voiceCard
            learned.learnReversal(original,rejected:proposal)
            if learned != voiceCard && voices.save(learned,appID,channel) { voiceCard = learned }
            countedVoice.insert(scope)
        }
        remember()
        proposal = original
        fromAPI = false
        warning = ""
        message = voiceCard.suggestion.contains(where:{ $0 > 0 }) ?
            "You restored the same style three times. Open My voice to save it for \(appName)." : "Using your words."
    }
    func undo() {
        guard let saved = previous, stage == .review else { return }
        original = saved.original
        proposal = saved.proposal
        warning = saved.warning
        channel = saved.channel
        fromAPI = saved.fromAPI
        message = ""
        previous = nil
    }
    func showResponse(_ edit: String) {
        guard stage == .review else { return }
        remember()
        fromAPI = true
        message = ""
        (proposal, warning) = rules.review(original, channel: channel.rawValue, proposal: edit)
    }
    private var canRequest: Bool {
        guard hasText, original.utf16.count <= 12000 else {
            message = "Use a shorter draft before requesting an edit."
            return false
        }
        if original.range(of: #"(?:slsh_live_|sk-proj-|github_pat_|ghp_)[\w-]{8,}|-----BEGIN [\w ]*PRIVATE KEY-----"#,
                          options: [.regularExpression, .caseInsensitive]) != nil {
            message = "Remove possible credentials before requesting an edit."
            return false
        }
        return true
    }
    func reviewAPI() {
        guard stage == .review, !inlineTyping, !inTransfer, !returnHeld, !copiedAndHidden, canRequest else { return }
        approved = ApprovedDraft(text: original, app: channel.rawValue, intensity: "standard")
        connectorStatus = .checking
        stage = .confirm
    }
    func refreshConnector() async {
        guard stage == .confirm, let frozen = approved else { return }
        let run = generation
        connectorStatus = .checking
        let result = await api.status()
        guard !Task.isCancelled, generation == run, approved == frozen, stage == .confirm else { return }
        connectorStatus = result
    }
    func cancelAPI() {
        guard stage == .confirm || stage == .sending else { return }
        let dispatched = writingStarted != nil
        generation += 1
        api.cancel()
        automaticRequest = false
        approved = nil
        stage = .review
        message = dispatched ? "Stopped waiting. A request already sent can still be billed." : ""
    }
    func sendApproved() {
        guard stage == .confirm, connectorStatus == .configured, let frozen = approved,
              frozen.text.utf8.elementsEqual(original.utf8), frozen.app == channel.rawValue else { return }
        dispatch(frozen,automatic:false)
    }
    private func dispatch(_ frozen:ApprovedDraft, automatic:Bool) {
        guard frozen.text.utf8.elementsEqual(original.utf8), frozen.app == channel.rawValue else {
            cancelAPI()
            return
        }
        generation += 1
        let run = generation
        stage = .sending
        if automatic { watchAnchor(run) }
        let version = editVersion
        if !automatic { metrics = DictationMetrics() }
        metrics.request()
        writingStarted = ProcessInfo.processInfo.systemUptime
        api.send(frozen, firstText:{ [weak self] in
            guard let self, self.generation == run else { return }
            self.metrics.firstToken()
        }, receivedUTF16: { [weak self] count in
            guard let self, self.generation == run, self.stage == .sending,
                  self.editVersion == version, self.approved == frozen else { return }
            self.replyMotion.receive(count)
        }) { [weak self] result in
            guard let self, self.generation == run, self.approved == frozen,
                  self.stage == .sending else { return }
            let stale = self.editVersion != version || self.channel.rawValue != frozen.app ||
                        !self.original.utf8.elementsEqual(frozen.text.utf8)
            self.approved = nil
            self.automaticRequest = false
            if stale {
                self.stage = .review
                self.regenerate()
                self.message = "Draft changed. The old response was discarded."
                return
            }
            switch result {
            case .success(let edit):
                self.metrics.completed()
                self.reviewOrDeliver(automatic: automatic) { self.showResponse(edit) }
            case .failure(let error):
                self.stage = .review
                self.message = error.localizedDescription
            }
        }
    }
    // Keep the live window in place during the synchronous final validation.
    // Expand the review UI only if it really needs to be shown.
    @Published private(set) var decidingDelivery = false
    @Published private var pendingPreview: InkPreview?
    @Published private var revealedVersion: UInt64?
    private var revealedAt:TimeInterval?
    private var approvalNotBefore:TimeInterval = 0
    func previewRevealed(_ item: InkPreview) {
        guard preview?.version == item.version, revealedVersion != item.version else { return }
        revealedAt = ProcessInfo.processInfo.systemUptime
        revealedVersion = item.version
    }
    func approvalIsCurrent(_ timestamp:TimeInterval) -> Bool {
        guard timestamp >= approvalNotBefore else { return false }
        guard let item = preview else { return true }
        guard !item.showingLive, item.version == revealedVersion, let revealedAt else { return false }
        return timestamp >= revealedAt
    }
    var preview: InkPreview? {
        guard let item = pendingPreview, stage == .review, !copiedAndHidden,
              item.version == editVersion, warning.isEmpty else { return nil }
        return item
    }
    // The live text is display-only. Each side is a new presentation, so a
    // key or click queued against either previous view cannot approve it.
    func comparePreview(_ item:InkPreview) {
        guard let current = preview, current.version == item.version,
              let reason = current.transcriptWarning, !inTransfer, !returnHeld else { return }
        editVersion &+= 1
        revealedAt = nil
        revealedVersion = nil
        pendingPreview = InkPreview(version:editVersion,before:current.before,after:current.after,
                                    anchor:current.anchor,transcriptWarning:reason,showingLive:!current.showingLive)
        resized?()
    }
    func copyPreview(_ item:InkPreview) {
        guard preview?.version == item.version else { return }
        copy()
    }
    func openReview(_ item: InkPreview, keepWords: Bool = false) {
        guard preview?.version == item.version, !item.showingLive, !inTransfer, !returnHeld else { return }
        // Dismissing the compact preview also removes its paint timestamp.
        // A queued key from either side of the comparison stays invalid.
        approvalNotBefore = ProcessInfo.processInfo.systemUptime
        pendingPreview = nil
        editVersion &+= 1
        if keepWords { keep() }
        resized?()
    }
    func acceptPreview(_ item: InkPreview) {
        guard preview?.version == item.version, canUse else { return }
        deliver()
    }
    private func reviewOrDeliver(automatic: Bool, prepare: () -> Void) {
        decidingDelivery = automatic && !reviewFirst
        defer {
            let needsReview = decidingDelivery && stage == .review && !copiedAndHidden
            decidingDelivery = false
            if needsReview { resized?() }
        }
        stage = .review
        prepare()
        metrics.ready()
        guard decidingDelivery, canUse else { return }
        // Ending dictation approves only the words spoken. Even a punctuation
        // edit needs a separate choice before insertion or clipboard fallback.
        if proposal.utf8.elementsEqual(original.utf8) {
            deliver()
        } else {
            revealedAt = nil
            revealedVersion = nil
            pendingPreview = InkPreview(version:editVersion, before:original, after:proposal,
                                        anchor:destination?.hasCurrentAnchor == true ? capturedCaret : nil)
        }
    }

    var canBegin: Bool {
        stage == .idle || (stage == .review && (copiedAndHidden || original.isEmpty && !canUndo))
    }
    func didShow() { copiedAndHidden = false }
    // Hold the reviewed version until Return is released. Never copy something
    // that arrived or was edited while the key was down.
    func prepareCopy() -> (() -> Void)? {
        if inlineTyping {
            let run = generation
            return { [weak self] in
                guard let self, self.generation == run else { return }
                self.reviewInline()
            }
        }
        guard canUse else { return nil }
        let run = generation, version = editVersion
        return { [weak self] in
            guard let self, run == self.generation, self.editVersion == version else { return }
            self.deliver()
        }
    }
    func deliver(copyIfUnavailable:Bool = true) {
        guard canUse else { return }
        let closingPreview = preview != nil
        defer {
            if closingPreview {
                pendingPreview = nil
                if !copiedAndHidden { resized?() }
            }
        }
        guard let target = destination else {
            if copyIfUnavailable { copy() }
            return
        }
        let run = generation, version = editVersion, text = proposal
        let liveLine = decidingDelivery ? ink : nil
        inTransfer = true
        destination = nil
        let outcome = target.commit(text) { self.generation == run && self.editVersion == version }
        inTransfer = false
        guard generation == run, editVersion == version else { return }
        switch outcome {
        case .inserted:
            metrics.delivered(inserted:true)
            liveComparison = nil
            copiedAndHidden = true
            message = "Inserted in \(target.label)."
            if fromPad { ProsePad.shared.didTransfer("Inserted.") }
            hidePanel?()
            if let liveLine, let showInk {
                showInk(target, liveLine, original, text)
            } else {
                receipt?("Inserted in \(target.label)")
            }
        case .unavailable:
            // A reviewed Insert can fail inside the final field check.
            // In that case Pad opens full review for an explicit Copy.
            if copyIfUnavailable { copy() }
            else { message = "The original position is unavailable. Copy the text to paste it." }
        case .uncertain:
            message = "Check the original field. Insertion could not be confirmed."
        }
    }
    func copy() {
        copy { text in
            let board = testPasteboard ?? NSPasteboard.general
            board.clearContents()
            return board.setString(text, forType: .string)
        }
    }
    func copy(write: (String) -> Bool) {
        guard canUse else { return }
        guard write(proposal) else {
            message = "Copy failed. Select the suggestion above."
            return
        }
        copiedAndHidden = true
        destination = nil
        liveComparison = nil
        metrics.delivered(inserted:false)
        message = "Copied. Paste with ⌘V."
        if fromPad { ProsePad.shared.didTransfer("Copied. Paste with ⌘V.") }
        hidePanel?()
        receipt?("Copied · paste with ⌘V")
    }
}
