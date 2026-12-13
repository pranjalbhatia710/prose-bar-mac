import Foundation

/// Display hints only. The checked result has already been committed.
enum InkDelta {
    // Keep contractions together. Other punctuation and emoji can change
    // independently of their neighbours, always at a grapheme boundary.
    private static func tokens(_ text: String) -> [Substring]? {
        guard text.utf8.prefix(4097).count <= 4096 else { return nil }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var result = [Substring]()
        var i = text.startIndex
        while i < text.endIndex {
            guard result.count < 256 else { return nil }
            let start = i
            i = text.index(after: i)
            if word(text[start]) {
                while i < text.endIndex {
                    let next = text.index(after: i)
                    if text[i] == "'" || text[i] == "’" {
                        guard next < text.endIndex, word(text[next]) else { break }
                    } else if !word(text[i]) { break }
                    i = next
                }
            }
            result.append(text[start..<i])
        }
        return result
    }

    /// UTF-16 offsets in the final string. A deletion leaves a zero-width stop.
    static func ranges(from: String, to: String) -> [NSRange] {
        guard let old = tokens(from), let new = tokens(to), old != new else { return [] }
        var removed = IndexSet(), inserted = IndexSet()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var offsets = [0]
        for token in new { offsets.append(offsets[offsets.count - 1] + token.utf16.count) }

        var result = [NSRange]()
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if !removed.contains(i) && !inserted.contains(j) {
                i += 1
                j += 1
                continue
            }
            // One consecutive run of removals and additions is a replacement.
            let first = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            var start = first, end = j
            while start < end && new[start].first?.isWhitespace == true { start += 1 }
            while start < end && new[end - 1].first?.isWhitespace == true { end -= 1 }
            if start == end { start = first } // Preserve a whitespace-only insertion.
            guard result.count < 8 else { return [] }
            result.append(NSRange(location: offsets[start], length: offsets[end] - offsets[start]))
        }
        return result
    }

    static func check() {
        precondition(ranges(from: "Lets meet friday", to: "Let’s meet Friday.") ==
            [NSRange(location: 0, length: 5), NSRange(location: 11, length: 7)])
        precondition(ranges(from: "go go now", to: "go GO now") == [NSRange(location: 3, length: 2)])
        precondition(ranges(from: "👋🏽 yes", to: "👋🏽 yes!") == [NSRange(location: 8, length: 1)])
        precondition(ranges(from: "A 👩‍💻", to: "A 🙂") == [NSRange(location: 2, length: 2)])
        precondition(ranges(from: "now, please", to: "now please") == [NSRange(location: 3, length: 0)])
        precondition(ranges(from: "wait", to: "") == [NSRange(location: 0, length: 0)])
        precondition(ranges(from: "a b", to: "a\nb") == [NSRange(location: 1, length: 1)])
        precondition(ranges(from: "café", to: "cafe\u{301}").isEmpty)
        precondition(ranges(from: "a", to: String(repeating: "a ", count: 129)).isEmpty)
    }
}
