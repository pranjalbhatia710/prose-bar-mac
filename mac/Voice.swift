import AppKit
import CryptoKit

// The local store accepts enumerated preferences and counts, never a draft.
// Identify the exact host and channel, even for two apps in the same category.
struct VoiceCard: Codable, Equatable {
    static let choices = [
        ["","keep casing","lowercase","sentence case"],
        ["","as written","use contractions","no contractions"],
        ["","keep punctuation","no final periods","add final periods"]
    ]
    var styles = [0,0,0]
    var shareStyle = false
    var examples = true
    var votes = [0,0,0]
    var recent = [0,0,0]
    var valid: Bool { [styles,votes,recent].allSatisfy { $0.count == 3 && $0.allSatisfy { (0...3).contains($0) } } }
    var tokens:[String] { styles.enumerated().map { Self.choices[$0.offset][$0.element] } }
    var suggestion:[Int] { (0..<3).map { votes[$0] >= 3 ? recent[$0] : 0 } }
    static func signals(_ value:String) -> [Int] {
        let line = value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let first = line.first, line.count > 2 else { return [0,0,0] }
        let opening = first.isLowercase ? 2 : first.isUppercase ? 3 : 0
        let contractions = line.range(of:#"(?i)\b(i|you|they|we|it|she|he)['’](m|ll|re|ve)\b"#,options:.regularExpression) != nil ? 2 :
            line.range(of:#"(?i)\b(i|you|they|we|it|she|he) (am|are|will|have)\b"#,options:.regularExpression) != nil ? 3 : 0
        let period = line.hasSuffix(".") && !line.hasSuffix("..") ? 3 : line.last?.isLetter == true ? 2 : 0
        return [opening,contractions,period]
    }
    mutating func learnReversal(_ original:String, rejected:String) {
        let chosen = Self.signals(original), other = Self.signals(rejected)
        for i in 0..<3 where chosen[i] > 0 && other[i] > 0 && other[i] != chosen[i] {
            votes[i] = recent[i] == chosen[i] ? min(3,votes[i]+1) : 1
            recent[i] = chosen[i]
        }
    }
}

@MainActor final class VoiceBook {
    private let root: URL?
    private var cached = [String:VoiceCard]()
    init(root:URL? = nil) { self.root = root }
    private func key(_ app:String, _ channel:Channel) -> String {
        SHA256.hash(data:Data((app+"\n"+channel.rawValue).utf8)).map { String(format:"%02x",$0) }.joined()
    }
    func load(_ app:String,_ channel:Channel) -> VoiceCard {
        let id = key(app,channel)
        if let known = cached[id] { return known }
        var value = VoiceCard()
        if let root, let data = try? Data(contentsOf:root.appendingPathComponent(id)),
           data.count < 2048, let read = try? JSONDecoder().decode(VoiceCard.self,from:data), read.valid {
            value = read
        }
        cached[id] = value
        return value
    }
    @discardableResult func save(_ value:VoiceCard,_ app:String,_ channel:Channel) -> Bool {
        guard value.valid else { return false }
        let id = key(app,channel)
        if let root {
            do {
                try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,
                                                        attributes:[.posixPermissions:0o700])
                let url = root.appendingPathComponent(id)
                try JSONEncoder().encode(value).write(to:url,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:url.path)
            } catch { return false }
        }
        cached[id] = value
        return true
    }
}

@MainActor final class VoiceDialog: NSObject {
    private let input = NSTextField()
    private var pickers:[NSPopUpButton] = []
    @objc func learn() {
        let signals = VoiceCard.signals(input.stringValue)
        for i in 0..<3 where signals[i] != 0 { pickers[i].selectItem(at:signals[i]) }
        input.stringValue = ""
    }
    func show(_ model:BarState) {
        let alert = NSAlert()
        var card = model.voiceCard
        alert.messageText = "My voice in \(model.appName)"
        let suggested = card.suggestion
        let ready = suggested.contains(where: { $0 > 0 })
        alert.informativeText = model.channel.label + " · Only this app and channel.\n" +
            (ready ? "The menus suggest choices you restored three times. Save to use them." :
             "Choose your style or try a sentence you wrote. The example stays on this Mac and is discarded.")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        let titles = ["Opening","Contractions","Final period"]
        let options = [["App default","Keep mine","Lowercase","Sentence case"],
                       ["App default","Keep mine","Use them","Expand them"],
                       ["App default","Keep mine","Omit","Add"]]
        for i in 0..<3 {
            let label = NSTextField(labelWithString:titles[i])
            label.widthAnchor.constraint(equalToConstant:112).isActive = true
            let menu = NSPopUpButton(frame:.zero,pullsDown:false)
            menu.addItems(withTitles:options[i])
            menu.selectItem(at:suggested[i] == 0 ? card.styles[i] : suggested[i])
            menu.setAccessibilityLabel(titles[i])
            menu.widthAnchor.constraint(equalToConstant:200).isActive = true
            pickers.append(menu)
            stack.addArrangedSubview(NSStackView(views:[label,menu]))
        }
        input.placeholderString = "One sentence in your voice"
        input.widthAnchor.constraint(equalToConstant:219).isActive = true
        let learn = NSButton(title:"Learn locally",target:self,action:#selector(learn))
        stack.addArrangedSubview(NSStackView(views:[input,learn]))
        let share = NSButton(checkboxWithTitle:"Include style choices in Prose API requests",target:nil,action:nil)
        share.state = card.shareStyle ? .on : .off
        stack.addArrangedSubview(share)
        let samples = NSButton(checkboxWithTitle:"Use approved examples with Slashy",target:nil,action:nil)
        samples.state = card.examples ? .on : .off
        if model.hasLinkedSamples { stack.addArrangedSubview(samples) }
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.addButton(withTitle:"Save for this app")
        alert.addButton(withTitle:"Cancel")
        alert.addButton(withTitle:"Reset")
        let answer = alert.runModal()
        input.stringValue = ""
        if answer == .alertThirdButtonReturn {
            card = VoiceCard()
            card.examples = false
        } else if answer == .alertFirstButtonReturn {
            card.styles = pickers.map(\.indexOfSelectedItem)
            card.shareStyle = share.state == .on
            card.examples = samples.state == .on
            card.votes = [0,0,0]
            card.recent = [0,0,0]
        } else { return }
        model.saveVoice(card)
    }
}
