import Foundation
import NaturalLanguage

/// One word of the script: where it is in the text, and its form for matching.
struct Token: Equatable {
    let range: NSRange
    let norm: String
}

enum TextTokenizer {
    /// Splits text into words. Uses NLTokenizer, so languages without spaces (Chinese, Japanese) also work.
    static func tokens(in text: String) -> [Token] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var out: [Token] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            let n = normalize(String(text[r]))
            if !n.isEmpty { out.append(Token(range: NSRange(r, in: text), norm: n)) }
            return true
        }
        return out
    }

    static func words(in text: String) -> [String] { tokens(in: text).map(\.norm) }

    static func wordCount(_ text: String) -> Int {
        // Fast path for normal text; NLTokenizer for text without spaces.
        let spaced = text.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
        if spaced > 0 && text.count / max(spaced, 1) < 20 { return spaced }
        return tokens(in: text).count
    }

    /// Lowercase, no accents, letters and digits only.
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Splits text into sentence ranges.
    static func sentences(in text: String) -> [Range<String.Index>] {
        let t = NLTokenizer(unit: .sentence)
        t.string = text
        return t.tokens(for: text.startIndex..<text.endIndex)
    }
}

enum WordSimilarity {
    /// 1 for the same word, partial credit for close spellings, 0 otherwise.
    static func score(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        if a.isEmpty || b.isEmpty { return 0 }
        let la = a.count, lb = b.count
        // Speech often returns "running" for "run", or a number joined differently.
        if min(la, lb) >= 3 && (a.hasPrefix(b) || b.hasPrefix(a)) { return 0.8 }
        let maxLen = max(la, lb)
        if maxLen <= 2 { return 0 }
        let dist = levenshtein(Array(a), Array(b))
        let ratio = 1 - Double(dist) / Double(maxLen)
        if ratio >= 0.75 { return 0.8 }
        if ratio >= 0.6 && maxLen >= 5 { return 0.5 }
        return 0
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
