import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Finds filler words, hedges and repeats in a script.
enum FillerAnalyzer {
    enum Kind: String { case filler, hedge, repeated }

    struct Mark: Equatable {
        var range: NSRange
        var kind: Kind
    }

    static let fillers = ["um", "uh", "erm", "er", "ah", "hmm", "like", "you know", "i mean", "basically", "actually",
                          "literally", "so yeah", "kind of", "sort of", "you see", "right so", "okay so", "anyway"]
    static let hedges = ["i think", "i guess", "i feel like", "i believe", "maybe", "perhaps", "probably", "just",
                         "a little bit", "somewhat", "fairly", "pretty much",
                         "i would say", "it seems", "in my opinion", "to be honest", "honestly"]

    static func marks(in text: String) -> [Mark] {
        let ns = text as NSString
        var out: [Mark] = []
        func scan(_ phrases: [String], _ kind: Kind) {
            for p in phrases {
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: p).replacingOccurrences(of: " ", with: "\\s+") + "\\b"
                guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
                for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    // "like" is a filler only between commas or at a clause start; keep "I like it".
                    if p == "like" {
                        let before = m.range.location > 0 ? ns.substring(with: NSRange(location: max(0, m.range.location - 2), length: min(2, m.range.location))) : ""
                        let afterLoc = NSMaxRange(m.range)
                        let after = afterLoc < ns.length ? ns.substring(with: NSRange(location: afterLoc, length: 1)) : ""
                        guard before.contains(",") || after == "," || m.range.location == 0 else { continue }
                    }
                    if !out.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
                        out.append(Mark(range: m.range, kind: kind))
                    }
                }
            }
        }
        scan(fillers, .filler)
        scan(hedges, .hedge)
        // Repeated words: "the the", "we we".
        if let re = try? NSRegularExpression(pattern: #"\b(\w+)(\s+\1\b)+"#, options: [.caseInsensitive]) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let r = m.range(at: 2)
                if !out.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) {
                    out.append(Mark(range: r, kind: .repeated))
                }
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// Counts filler words in heard speech (for Rehearsal Coach).
    static func fillerCount(inSpoken words: [String]) -> Int {
        let single: Set<String> = ["um", "uh", "erm", "er", "ah", "hmm", "uhm", "umm"]
        var n = words.filter { single.contains($0) }.count
        let joined = " " + words.joined(separator: " ") + " "
        for p in ["you know", "i mean", "kind of", "sort of", "basically", "literally"] {
            n += joined.components(separatedBy: " \(p) ").count - 1
        }
        return n
    }
}

/// Rewrites a draft as a clean spoken script.
/// Uses Apple Intelligence on this Mac when it is available; otherwise a rule-based cleanup.
enum MagicPolish {
    enum Engine: String { case appleIntelligence = "Apple Intelligence", rules = "On-device rules" }

    static var appleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(let r):
                switch r {
                case .deviceNotEligible: return "This Mac does not support Apple Intelligence."
                case .appleIntelligenceNotEnabled: return "Apple Intelligence is off. Turn it on in System Settings."
                case .modelNotReady: return "Apple Intelligence is still downloading."
                @unknown default: return "Apple Intelligence is not available."
                }
            }
        }
        #endif
        return "Apple Intelligence needs macOS 26 or later."
    }

    static let instructions = """
    You edit scripts that a person will read aloud on camera.
    Rewrite the user's text as natural spoken language: short sentences, plain words, clear rhythm.
    Remove filler words, hedges and repeated phrases.
    Keep the meaning, every fact, every number and name, and the speaker's own voice and point of view.
    Do not add new facts, greetings, headings, lists, markdown or commentary.
    Reply with only the rewritten script.
    """

    static func polish(_ text: String) async -> (String, Engine) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), appleIntelligenceAvailable {
            if let out = try? await polishWithModel(text), !out.isEmpty {
                return (out, .appleIntelligence)
            }
        }
        #endif
        return (rulePolish(text), .rules)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func polishWithModel(_ text: String) async throws -> String {
        // The model's context is small: polish paragraph groups of up to ~1,200 characters.
        var chunks: [String] = []
        var cur = ""
        for para in text.components(separatedBy: "\n\n") {
            if cur.count + para.count > 1200, !cur.isEmpty { chunks.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : "\n\n") + para
        }
        if !cur.isEmpty { chunks.append(cur) }
        var out: [String] = []
        for c in chunks {
            if c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(c); continue }
            let session = LanguageModelSession(instructions: instructions)
            let r = try await session.respond(to: c, options: GenerationOptions(temperature: 0.3))
            out.append(stripWrapper(r.content))
        }
        return out.joined(separator: "\n\n")
    }
    #endif

    /// Removes a leading "Here is…:" line or quotes if the model adds them.
    static func stripWrapper(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.components(separatedBy: "\n").first, first.lowercased().hasPrefix("here"), first.hasSuffix(":") {
            t = String(t.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if t.hasPrefix("\"") && t.hasSuffix("\"") && t.count > 2 { t = String(t.dropFirst().dropLast()) }
        return t
    }

    /// Removes the marked fillers, hedges and repeats, then fixes spacing and capitals.
    static func rulePolish(_ text: String) -> String {
        let marks = FillerAnalyzer.marks(in: text)
        let ns = NSMutableString(string: text)
        for m in marks.reversed() {
            // Also remove a comma right after the removed phrase ("So, um, we" -> "So, we").
            var r = m.range
            let after = NSMaxRange(r)
            if after < ns.length, ns.substring(with: NSRange(location: after, length: 1)) == "," { r.length += 1 }
            ns.replaceCharacters(in: r, with: "")
        }
        var s = ns as String
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+([,.!?;:])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #",\s*,"#, with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([.!?])\s*,"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^[ \t]*,\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^[ \t]+"#, with: "", options: .regularExpression)
        // Capital letter at the start of each sentence.
        var out = ""
        var capNext = true
        for ch in s {
            if capNext, ch.isLetter { out.append(contentsOf: ch.uppercased()); capNext = false; continue }
            if ".!?\n".contains(ch) { capNext = true } else if !ch.isWhitespace { capNext = false }
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
