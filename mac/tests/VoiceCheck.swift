import AppKit

@MainActor func checkVoices() {
    let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:store) }
    let slack = "com.tinyspeck.slackmacgap"
    let teams = "com.microsoft.teams2"
    let book = VoiceBook(root:store)
    var card = VoiceCard()
    let draft = "we will bring quartz."
    let edit = "We'll bring quartz"
    for _ in 0..<2 { card.learnReversal(draft,rejected:edit) }
    precondition(card.suggestion == [0,0,0])
    card.learnReversal(draft,rejected:edit)
    precondition(card.suggestion == [2,3,3])
    precondition(card.styles == [0,0,0] && !card.shareStyle)
    card.styles = [2,2,2]
    precondition(book.save(card,slack,.slack))
    let fresh = VoiceBook(root:store)
    precondition(fresh.load(slack,.slack) == card)
    precondition(fresh.load(teams,.slack) == VoiceCard())
    precondition(fresh.load(slack,.messages) == VoiceCard())
    let files = try! FileManager.default.contentsOfDirectory(at:store,includingPropertiesForKeys:nil)
    precondition(files.count == 1)
    let stored = try! String(contentsOf:files[0],encoding:.utf8)
    precondition(!stored.contains("quartz") && !stored.contains(slack))
    precondition(BarState.sampleOwner("com.apple.MobileSMS",.messages))
    precondition(!BarState.sampleOwner("com.apple.Notes",.messages))
    precondition(!BarState.sampleOwner(teams,.messages))
    let model = BarState()
    model.stage = .review
    model.chooseApp(slack,name:"Slack")
    model.update("We will bring quartz.")
    model.saveVoice(card)
    let inSlack = model.proposal
    model.chooseApp(teams,name:"Teams")
    model.regenerate()
    precondition(model.voiceCard == VoiceCard() && model.proposal != inSlack)
    model.chooseApp(slack,name:"Slack")
    model.regenerate()
    precondition(model.voiceCard == card && model.proposal == inSlack)
    model.saveVoice(VoiceCard())
    precondition(model.voiceCard == VoiceCard())
    print("PASS  Slack and Teams differed for the same sentence. Voice settings survived reload, reset and channel switching. Three reversals suggested a setting without saving text.")
}
