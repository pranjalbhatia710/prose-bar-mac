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
            else if ["can't","cant","cannot"].contains(word) { normalized += ["can","not"] }
            else if ["won't","wont"].contains(word) { normalized += ["will","not"] }
            else if word.hasSuffix("n't") { normalized += [String(word.dropLast(3)),"not"] }
            else if word.hasSuffix("'ll") { normalized += [String(word.dropLast(3)),"will"] }
            else { normalized.append(word) }
        }
        return normalized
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
        let a = Array(live.dropFirst(shared))
        let b = Array(resolved.dropFirst(shared))
        if negatedModal || a.filter(denial.contains) != b.filter(denial.contains) {
            return "A negative changed between the live words and the final transcript. Check before inserting."
        }
        if a.filter(commitment.contains) != b.filter(commitment.contains) {
            return "The live words and final transcript disagree about a commitment. Check before inserting."
        }
        let dateOrNumber:(String)->Bool = { timing.contains($0) || $0.contains(where:\.isNumber) }
        let first = a.filter(dateOrNumber), last = b.filter(dateOrNumber)
        if !first.isEmpty && !last.starts(with:first) {
            return "The live words and final transcript disagree on a date, time or number. Check before inserting."
        }
        return nil
    }
}
