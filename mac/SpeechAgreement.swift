import Foundation

/// Compare the visible partial with the independent full-take result. Both
/// can be wrong. A disagreement can request review, never "fix" either text.
enum SpeechAgreement {
    private static let numbers = [
        "zero","one","two","three","four","five","six","seven","eight","nine",
        "ten","eleven","twelve","thirteen","fourteen","fifteen","sixteen",
        "seventeen","eighteen","nineteen","twenty"
    ]
    private static let denial:Set<String> = ["no","not","never","none","nothing","neither","without","nobody"]
    private static let tens = ["thirty":30,"forty":40,"fifty":50,"sixty":60,"seventy":70,
                               "eighty":80,"ninety":90]
    private static let scales = ["hundred":100,"thousand":1000,"million":1_000_000,
                                  "billion":1_000_000_000,"trillion":1_000_000_000_000]
    private static let commitment:Set<String> = [
        "can","could","may","might","maybe","would","will","should","must",
        "shall","possibly","probably","definitely","promise","guarantee","tentatively"
    ]
    private static let timing:Set<String> = [
        "before","after","by","until","since","noon","midnight","tomorrow","today","yesterday","tonight",
        "monday","tuesday","wednesday","thursday","friday","saturday","sunday","am","pm",
        "january","february","march","april","june","july","august","september","october","november","december"
    ]
    private static func normalize(_ words:[String]) -> [String] {
        var normalized = [String]()
        for word in words {
            if let index = numbers.firstIndex(of:word) { normalized.append(String(index)) }
            else if let number = tens[word] { normalized.append(String(number)) }
            else if let scale = scales[word] {
                // Compare simple spoken quantities numerically. Unrecognized
                // scale constructions stay explicit and may request review.
                if let prior = normalized.last, let factor = Int(prior),
                   factor > 0 && factor < 1000 {
                    normalized[normalized.count-1] = String(factor * scale)
                } else { normalized.append(word) }
            }
            else if ["can't","cant","cannot"].contains(word) { normalized += ["can","not"] }
            else if ["won't","wont"].contains(word) { normalized += ["will","not"] }
            else if word == "i'm" { normalized += ["i","am"] }
            else if word.hasSuffix("n't") { normalized += [String(word.dropLast(3)),"not"] }
            else if word.hasSuffix("'ll") { normalized += [String(word.dropLast(3)),"will"] }
            else { normalized.append(word) }
        }
        return normalized
    }

    // The same count of "not" can reverse the instruction. Include the
    // neighboring words so "not Sam" cannot silently become "not Alex".
    private static func negatives(_ words:[String]) -> [[String]] {
        words.indices.filter { denial.contains(words[$0]) }.map { i in
            Array(words[max(0,i-1)..<min(words.count,i+2)])
        }
    }

    static func review(preview:String, final:String) -> String? {
        guard !preview.isEmpty, !final.isEmpty, preview != final else { return nil }
        guard let p = DictationMetrics.words(preview), let f = DictationMetrics.words(final) else {
            return "Check the full transcript before using this long take."
        }
        let live = normalize(p), resolved = normalize(f)
        guard !live.isEmpty, live != resolved else { return nil }
        let shared = zip(live,resolved).prefix(while:{ $0.0 == $0.1 }).count
        // "I can" becoming "I cannot" can be a normal continuation, but the
        // meaning reversed after the positive modal was already on screen.
        let negatedModal = shared > 0 && commitment.contains(live[shared-1]) &&
                           resolved.dropFirst(shared).first == "not"
        if shared == live.count && !negatedModal { return nil }
        // Losing an ending can turn a conditional offer into a firm promise
        // even when every remaining word, number and date agrees.
        if shared == resolved.count {
            return "The final transcript dropped the end of the live words. Check the ending before inserting."
        }
        let a = Array(live.dropFirst(shared))
        let b = Array(resolved.dropFirst(shared))
        let conditions:Set<String> = ["if","unless","provided","assuming","pending","contingent"]
        if a.filter(conditions.contains) != b.filter(conditions.contains) {
            return "A condition changed between the live words and the final transcript. Check before inserting."
        }
        if negatedModal || negatives(live) != negatives(resolved) {
            return "A negative changed between the live words and the final transcript. Check before inserting."
        }
        if a.filter(commitment.contains) != b.filter(commitment.contains) {
            return "The live words and final transcript disagree about a commitment. Check before inserting."
        }
        let dateOrNumber:(String)->Bool = { timing.contains($0) || scales[$0] != nil || $0.contains(where:\.isNumber) }
        let first = a.filter(dateOrNumber), last = b.filter(dateOrNumber)
        if !first.isEmpty && !last.starts(with:first) {
            return "The live words and final transcript disagree on a date, time or number. Check before inserting."
        }
        return nil
    }
}
