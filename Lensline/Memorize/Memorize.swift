import Observation
import SwiftUI

/// Splits a script into passages (one idea each) and scores recall.
enum MemorizePlanner {
    /// Paragraphs, joined when short and split by sentence when long. Aims for 20–70 words.
    static func passages(from text: String) -> [String] {
        let paras = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [String] = []
        var buffer = ""
        func words(_ s: String) -> Int { TextTokenizer.wordCount(s) }
        for p in paras {
            if words(p) > 70 {
                if !buffer.isEmpty { out.append(buffer); buffer = "" }
                var chunk = ""
                for r in TextTokenizer.sentences(in: p) {
                    let sentence = String(p[r]).trimmingCharacters(in: .whitespaces)
                    if words(chunk) + words(sentence) > 60, !chunk.isEmpty { out.append(chunk); chunk = "" }
                    chunk += (chunk.isEmpty ? "" : " ") + sentence
                }
                if !chunk.isEmpty { buffer = chunk }
            } else {
                buffer += (buffer.isEmpty ? "" : "\n") + p
                if words(buffer) >= 20 { out.append(buffer); buffer = "" }
            }
        }
        if !buffer.isEmpty {
            if let last = out.last, words(buffer) < 12, words(last) + words(buffer) <= 80 {
                out[out.count - 1] = last + "\n" + buffer
            } else {
                out.append(buffer)
            }
        }
        return out
    }

    /// Which words to hide at a level. 0 shows all, 4 hides all.
    static func hidden(wordCount n: Int, level: Int) -> Set<Int> {
        switch level {
        case ..<1: return []
        case 1: return Set((0..<n).filter { $0 % 3 == 2 })
        case 2: return Set((0..<n).filter { $0 % 3 != 0 })
        case 3: return Set((0..<n).filter { $0 % 6 != 0 })
        default: return Set(0..<n)
        }
    }

    /// Marks passage words as recalled from heard words, in order, allowing small slips.
    static func recall(passage: [String], heard: [String], already: Set<Int> = []) -> Set<Int> {
        var got = already
        var p = 0
        for w in heard {
            var j = p
            var found: Int?
            while j < min(p + 6, passage.count) {
                if WordSimilarity.score(w, passage[j]) >= 0.8 { found = j; break }
                j += 1
            }
            if let f = found { got.insert(f); p = f + 1 }
        }
        return got
    }
}

/// Days in a row with practice, kept across launches.
enum PracticeStreak {
    private static let dayKey = "memorizeLastDay", countKey = "memorizeStreak"

    static var current: Int {
        let d = UserDefaults.standard
        guard let last = d.object(forKey: dayKey) as? Date else { return 0 }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: last),
                                                   to: Calendar.current.startOfDay(for: Date())).day ?? 99
        return days <= 1 ? d.integer(forKey: countKey) : 0
    }

    static func recordPractice() {
        let d = UserDefaults.standard
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        if let last = d.object(forKey: dayKey) as? Date {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: last), to: today).day ?? 99
            if days == 0 { return }
            d.set(days == 1 ? d.integer(forKey: countKey) + 1 : 1, forKey: countKey)
        } else {
            d.set(1, forKey: countKey)
        }
        d.set(today, forKey: dayKey)
    }
}

@MainActor
@Observable
final class MemorizeSession {
    enum Phase { case revisit, recall, check }

    let scriptID: UUID
    let passages: [String]
    private(set) var tokens: [[Token]]
    var index = 0
    var phase: Phase = .revisit
    var level = 2
    private(set) var recalled: Set<Int> = []
    private(set) var revealed: Set<Int> = []
    private(set) var combo = 0
    private(set) var bestCombo = 0
    private(set) var lastScore: Double?
    let voice = VoiceInput()
    @ObservationIgnored private var heardBefore: [String] = []
    @ObservationIgnored private var heardNow: [String] = []

    init(script: Script) {
        scriptID = script.id
        passages = MemorizePlanner.passages(from: script.fullText)
        tokens = passages.map { TextTokenizer.tokens(in: $0) }
        voice.onUpdate = { [weak self] u in self?.handle(u) }
        // Start at the first passage that is not mastered.
        let mastery = script.mastery
        index = passages.indices.first { (mastery[$0]?.bestScore ?? 0) < 0.9 } ?? 0
    }

    var words: [String] { tokens[safe: index]?.map(\.norm) ?? [] }
    var hidden: Set<Int> { MemorizePlanner.hidden(wordCount: words.count, level: level) }

    func beginRecall() {
        recalled = []
        revealed = []
        heardBefore = []
        heardNow = []
        phase = .recall
        let p = Prefs.shared
        voice.setNoiseGate(enabled: p.noiseGateEnabled, dB: p.noiseGateDB)
        Task { await voice.start(locale: Locale(identifier: p.speechLocaleID), onDeviceOnly: p.onDeviceOnly, contextualStrings: []) }
    }

    func reveal(_ i: Int) { revealed.insert(i) }

    func check(store: ScriptStore) {
        voice.stop()
        phase = .check
        let total = max(words.count, 1)
        let good = recalled.subtracting(revealed).count
        let score = Double(good) / Double(total)
        lastScore = score
        if score >= 0.9 { combo += 1; bestCombo = max(bestCombo, combo) } else { combo = 0 }
        let i = index
        store.updateQuietly(scriptID) { s in
            var m = s.mastery[i] ?? PassageMastery()
            m.bestScore = max(m.bestScore, score)
            m.attempts += 1
            m.lastPracticed = Date()
            s.mastery[i] = m
        }
        PracticeStreak.recordPractice()
    }

    func next() {
        voice.stop()
        if index < passages.count - 1 { index += 1 }
        phase = .revisit
        lastScore = nil
    }

    func go(to i: Int) {
        voice.stop()
        index = i
        phase = .revisit
        lastScore = nil
    }

    func retry() {
        phase = .revisit
        lastScore = nil
    }

    private func handle(_ u: SpeechStream.Update) {
        guard phase == .recall else { return }
        if u.newTask { heardBefore += heardNow; heardNow = [] }
        heardNow = u.words
        recalled = MemorizePlanner.recall(passage: words, heard: heardBefore + heardNow)
    }
}

struct MemorizeView: View {
    @State var session: MemorizeSession
    let store: ScriptStore

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { session.index }, set: { if let v = $0 { session.go(to: v) } })) {
                ForEach(session.passages.indices, id: \.self) { i in
                    let m = store.script(id: session.scriptID)?.mastery[i]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.passages[i]).lineLimit(2).font(.callout)
                        ProgressView(value: m?.bestScore ?? 0)
                            .tint((m?.bestScore ?? 0) >= 0.9 ? .green : .accentColor)
                    }
                    .tag(i)
                    .padding(.vertical, 2)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(alignment: .leading, spacing: 18) {
                header
                passageText
                Spacer()
                controls
            }
            .padding(24)
        }
        .frame(minWidth: 820, minHeight: 500)
        .onDisappear { session.voice.stop() }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Label("Passage \(session.index + 1) of \(session.passages.count)", systemImage: "text.book.closed")
                .font(.headline)
            Spacer()
            Label("\(PracticeStreak.current)-day streak", systemImage: "flame.fill").foregroundStyle(.orange)
            if session.combo > 1 { Label("\(session.combo) in a row", systemImage: "bolt.fill").foregroundStyle(.yellow) }
        }
    }

    private var phaseTitle: String {
        switch session.phase {
        case .revisit: return "Revisit: read it once, out loud."
        case .recall: return "Recall: say it from memory. Words fill in as you say them."
        case .check: return "Check: green you said, red you missed."
        }
    }

    private var passageText: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(phaseTitle).foregroundStyle(.secondary)
            ScrollView {
                FlowText(tokens: session.tokens[safe: session.index] ?? [], source: session.passages[safe: session.index] ?? "",
                         style: { i in style(for: i) }, onTap: { i in if session.phase == .recall { session.reveal(i) } })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func style(for i: Int) -> FlowText.WordStyle {
        switch session.phase {
        case .revisit: return .plain
        case .recall:
            if session.revealed.contains(i) { return .revealed }
            if session.recalled.contains(i) { return .correct }
            return session.hidden.contains(i) ? .hidden : .plain
        case .check:
            if session.recalled.contains(i) && !session.revealed.contains(i) { return .correct }
            return .missed
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack {
            switch session.phase {
            case .revisit:
                Text("Hide words")
                Picker("", selection: $session.level) {
                    Text("Few").tag(1); Text("Half").tag(2); Text("Most").tag(3); Text("All").tag(4)
                }
                .pickerStyle(.segmented).frame(width: 240)
                Spacer()
                Button("Start recall") { session.beginRecall() }.buttonStyle(.borderedProminent).keyboardShortcut(.return)
            case .recall:
                Waveform(levels: Array(session.voice.history.suffix(12)), active: session.voice.isListening).frame(width: 60, height: 16)
                if let e = session.voice.errorMessage { Text(e).font(.caption).foregroundStyle(.red) }
                Text("Click a hidden word to peek at it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Check myself") { session.check(store: store) }.buttonStyle(.borderedProminent).keyboardShortcut(.return)
            case .check:
                if let s = session.lastScore {
                    Text("\(Int(s * 100))% recalled").font(.title3.bold()).foregroundStyle(s >= 0.9 ? .green : .orange)
                }
                Spacer()
                Button("Try again") { session.retry() }
                Button(session.index < session.passages.count - 1 ? "Next passage" : "Done") { session.next() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return)
            }
        }
    }
}

/// Wraps words like text, styling each word on its own.
struct FlowText: View {
    enum WordStyle { case plain, hidden, correct, missed, revealed }
    let tokens: [Token]
    let source: String
    let style: (Int) -> WordStyle
    let onTap: (Int) -> Void

    var body: some View {
        let ns = source as NSString
        FlowLayout(spacing: 6, lineSpacing: 10) {
            ForEach(tokens.indices, id: \.self) { i in
                let word = ns.substring(with: tokens[i].range)
                let trailing = trailingPunctuation(after: i, ns: ns)
                wordView(word + trailing, style(i))
                    .onTapGesture { onTap(i) }
            }
        }
        .font(.system(size: 22, weight: .medium))
    }

    private func trailingPunctuation(after i: Int, ns: NSString) -> String {
        let end = NSMaxRange(tokens[i].range)
        let next = i + 1 < tokens.count ? tokens[i + 1].range.location : ns.length
        guard next > end else { return "" }
        return ns.substring(with: NSRange(location: end, length: next - end)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private func wordView(_ w: String, _ s: WordStyle) -> some View {
        switch s {
        case .plain: Text(w)
        case .correct: Text(w).foregroundStyle(.green)
        case .missed: Text(w).foregroundStyle(.red)
        case .revealed: Text(w).foregroundStyle(.orange)
        case .hidden:
            Text(String(w.prefix(1)) + String(repeating: "_", count: max(w.count - 1, 1)))
                .foregroundStyle(.secondary)
        }
    }
}

/// Simple wrapping layout.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += lineH + lineSpacing; x = 0; lineH = 0 }
            x += s.width + spacing
            lineH = max(lineH, s.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += lineH + lineSpacing; x = bounds.minX; lineH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            lineH = max(lineH, s.height)
        }
    }
}
