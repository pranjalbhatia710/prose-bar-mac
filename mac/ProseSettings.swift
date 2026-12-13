import AppKit

// Session preferences live only in this process. The secure field is never
// pre-filled, written to defaults, or included in a document or log.
@MainActor enum ProseSettings {
    static func present(_ model:BarState) {
        let dialog = NSAlert()
        dialog.messageText = "Dictation & Prose API"
        dialog.informativeText = """
        Press ⌥⇧Space to start and again to finish. Select Prose Bar in the input menu for direct insertion. In other apps, look for Try direct insertion in the Prose menu. Turn off Type what I say before enabling rewrites.
        """
        dialog.addButton(withTitle:"Apply")
        dialog.addButton(withTitle:"Cancel")
        if model.sessionKeyActive { dialog.addButton(withTitle:"Disconnect for now") }
        let key = NSSecureTextField(frame:.zero)
        key.placeholderString = model.sessionKeyActive ? "Key in memory · leave blank to keep" : "Optional Slashy key · slsh_live_…"
        key.setAccessibilityLabel("Slashy API key for this session")
        key.font = .systemFont(ofSize:14)
        let review = NSButton(checkboxWithTitle:"Open full review even for unchanged dictation",target:nil,action:nil)
        review.toolTip = "Edited dictation always waits for your approval."
        review.state = model.reviewFirst ? .on : .off
        let auto = NSButton(checkboxWithTitle:"Use Prose API for each dictation",target:nil,action:nil)
        auto.state = model.useAPIForSpeech ? .on : .off
        let details = NSTextField(wrappingLabelWithString:"Enabling this sends each finished transcript and channel instructions to Slashy. Charges may apply. Audio and destination text stay on this Mac.")
        let route = NSTextField(wrappingLabelWithString:model.workspaceKey ?
            "Your private .env is linked. Approved examples are shared only with their matching app and channel. Check My voice to change this. An optional replacement key lasts until quit." :
            "An entered key goes directly to Slashy and lasts until quit. Otherwise only use a trusted connector at 127.0.0.1:8765. Leave API off for local writing.")
        let modern = NSButton(checkboxWithTitle:"Use SpeechAnalyzer for US English (beta)",target:nil,action:nil)
        modern.state = model.modernSpeech ? .on : .off
        let fast = NSButton(checkboxWithTitle:"Type what I say · skip edits and review",target:nil,action:nil)
        fast.state = model.verbatim ? .on : .off
        let stack = NSStackView(views:[fast,review,key,route,auto,details])
        if model.streaming {
            stack.insertArrangedSubview(NSTextField(labelWithString:"Parakeet · change engine in Set up Prose"),at:0)
        } else if #available(macOS 26.0,*) { stack.insertArrangedSubview(modern,at:0) }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        for note in [route,details] {
            note.font = .systemFont(ofSize:12)
            note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth = 360
        }
        for control in [route,details,key] { control.widthAnchor.constraint(equalToConstant:360).isActive = true }
        key.heightAnchor.constraint(equalToConstant:26).isActive = true
        stack.frame.size = stack.fittingSize
        dialog.accessoryView = stack
        NSApp.activate()
        let choice = dialog.runModal()
        defer { key.stringValue = "" }
        if choice == .alertThirdButtonReturn { _ = model.configureKey(""); return }
        guard choice == .alertFirstButtonReturn else { return }
        if fast.state == .on && (review.state == .on || auto.state == .on) {
            let alert = NSAlert()
            alert.messageText = "Choose one dictation mode"
            alert.informativeText = "Turn off Type what I say to enable rewrites or full review. Settings are unchanged."
            alert.runModal()
            return
        }
        if !key.stringValue.isEmpty {
            guard key.stringValue.hasPrefix("slsh_live_"), key.stringValue.utf8.count > 16,
                  model.configureKey(key.stringValue) else {
                let alert = NSAlert()
                alert.messageText = "Check the Slashy key"
                alert.informativeText = "Use a Slashy API key with the slsh_live_ prefix and no extra spaces. Settings are unchanged."
                alert.runModal()
                return
            }
        }
        model.setVerbatim(fast.state == .on)
        model.setEngine(streaming:model.streaming, modern:modern.state == .on)
        model.reviewFirst = review.state == .on
        model.useAPIForSpeech = auto.state == .on
        UserDefaults.standard.set(model.reviewFirst,forKey:"ReviewDictation")
        if model.workspaceKey {
            UserDefaults.standard.set(model.useAPIForSpeech,forKey:"EditDictationWithProse")
        }
    }
}
