import Foundation

/// Finds the speaker's place in the script from live speech.
///
/// Method: take the last few heard words. Align them with the script near the current place
/// (local alignment, Smith-Waterman, with fuzzy word scores). Small steps need one good word.
/// Bigger jumps need more matched words. If nothing near fits, search the whole script,
/// so a skipped sentence is found. If the speaker stops, the place does not change.
struct ScriptMatcher {
    let words: [String]
    /// Index of the next word to say. 0...words.count.
    private(set) var position: Int = 0
    /// Script words that were matched to speech.
    private(set) var heard = IndexSet()

    /// Transcript words before this index were spoken before the last jump. They are ignored.
    private var baseline = 0
    private var lastTranscriptCount = 0

    // Tuning
    static let tailLength = 8
    static let lookBehind = 6
    static let lookAhead = 40
    static let gap = 0.5
    static let mismatch = -0.6

    init(words: [String], position: Int = 0) {
        self.words = words
        self.position = min(max(position, 0), words.count)
    }

    var isAtEnd: Bool { position >= words.count }

    /// Call when the speech engine starts a new recognition task (its transcript starts again from empty).
    mutating func beginNewTranscript() {
        baseline = 0
        lastTranscriptCount = 0
    }

    /// Call after the user moves the place by hand. Words already in the transcript are ignored.
    mutating func jump(to newPosition: Int) {
        position = min(max(newPosition, 0), words.count)
        baseline = lastTranscriptCount
    }

    /// Feeds the full transcript of the current recognition task (normalized words).
    /// Returns true when the position changed.
    @discardableResult
    mutating func update(transcript: [String]) -> Bool {
        lastTranscriptCount = transcript.count
        if baseline > transcript.count { baseline = transcript.count }
        let fresh = transcript[baseline...].filter { !$0.isEmpty }
        guard !fresh.isEmpty, !words.isEmpty else { return false }
        let tail = Array(fresh.suffix(Self.tailLength))

        // 1. Near the current place.
        let lo = max(0, position - Self.lookBehind)
        let hi = min(words.count, position + Self.lookAhead)
        if lo < hi, let hit = bestEnd(tail: tail, from: lo, to: hi, near: position) {
            // Already at this place (same words heard again, or a pause): nothing to do.
            if hit.end + 1 == position && hit.score >= 0.8 { return false }
            if accept(endIndex: hit.end, score: hit.score) {
                return move(to: hit.end + 1, matched: hit.matched)
            }
        }

        // 2. Anywhere in the script, for skipped or repeated passages. Needs a strong match.
        if tail.count >= 4, let hit = bestEnd(tail: tail, from: 0, to: words.count, near: nil, requireUnique: true),
           hit.score >= 3.2, abs(hit.end + 1 - position) > 2 {
            return move(to: hit.end + 1, matched: hit.matched)
        }
        return false
    }

    private func accept(endIndex j: Int, score: Double) -> Bool {
        let newPos = j + 1
        if newPos == position { return false }
        let step = j - position   // 0 means the next expected word
        if newPos > position {
            if step <= 2 { return score >= 0.8 }
            if step <= 12 { return score >= 1.8 }
            return score >= 2.5
        }
        // Backward: only for a clear re-read, never for small jitter.
        return newPos < position - 2 && score >= 3.0
    }

    private mutating func move(to newPos: Int, matched: [Int]) -> Bool {
        let clamped = min(max(newPos, 0), words.count)
        for m in matched { heard.insert(m) }
        guard clamped != position else { return false }
        position = clamped
        return true
    }

    private struct Hit {
        var end: Int
        var score: Double
        var matched: [Int]
    }

    /// Local alignment of `tail` against words[from..<to].
    /// Returns the script index where the alignment ends on the last heard word (or the one before it).
    private func bestEnd(tail: [String], from: Int, to: Int, near: Int?, requireUnique: Bool = false) -> Hit? {
        let n = tail.count, m = to - from
        guard n > 0, m > 0 else { return nil }
        // H: best local alignment ending at (i, j). D: same, but (i, j) itself is aligned (diagonal).
        var H = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        var D = H
        var S = H  // similarity of the diagonal step, for traceback
        for i in 1...n {
            let a = tail[i - 1]
            for j in 1...m {
                let sim = WordSimilarity.score(a, words[from + j - 1])
                let s = sim > 0 ? sim : Self.mismatch
                S[i][j] = sim
                let diag = H[i - 1][j - 1] + s
                D[i][j] = diag
                H[i][j] = max(0, diag, H[i - 1][j] - Self.gap, H[i][j - 1] - Self.gap)
            }
        }
        var best: (j: Int, i: Int, raw: Double, adj: Double)?
        var second: (j: Int, raw: Double)?
        for j in 1...m {
            let sIdx = from + j - 1
            // The last heard word is often cut off or wrong in a live result: allow skipping it.
            let candidates: [(Int, Double)] = [(n, D[n][j]), (max(n - 1, 1), n > 1 ? D[n - 1][j] - 0.3 : -1)]
            for (i, raw) in candidates where raw > 0 && S[i][j] > 0 {
                var adj = raw
                if let near {
                    adj -= sIdx >= near ? 0.03 * Double(sIdx - near) : 0.15 * Double(near - 1 - sIdx)
                }
                if best == nil || adj > best!.adj {
                    if let b = best, abs(b.j - sIdx) > 3 { second = (b.j, b.raw) }
                    best = (sIdx, i, raw, adj)
                } else if let b = best, abs(b.j - sIdx) > 3, second == nil || raw > second!.raw {
                    second = (sIdx, raw)
                }
            }
        }
        guard let b = best else { return nil }
        if requireUnique, let s = second, s.raw > b.raw - 0.3 { return nil }

        // Traceback to list the script words that matched.
        var matched: [Int] = []
        var i = b.i, j = b.j - from + 1
        while i > 0 && j > 0 && H[i][j] > 0 {
            if abs(H[i][j] - D[i][j]) < 1e-9 || (i == b.i && j == b.j - from + 1) {
                if S[i][j] > 0 { matched.append(from + j - 1) }
                i -= 1; j -= 1
            } else if abs(H[i][j] - (H[i - 1][j] - Self.gap)) < 1e-9 {
                i -= 1
            } else {
                j -= 1
            }
        }
        return Hit(end: b.j, score: b.raw, matched: matched)
    }
}
