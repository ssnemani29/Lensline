import Observation
import SwiftUI

/// A practice run: follows your voice through the whole script and tracks pace, pauses, fillers,
/// skipped phrases and framing. Cues for the next line show before you get there.
@MainActor
@Observable
final class RehearsalSession: PrompterTextSource {
    let script: Script
    let voice = VoiceInput()
    let framing = FramingMonitor()
    let text: String
    let tokens: [Token]

    private(set) var isRunning = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var currentWord = 0
    private(set) var rollingWPM: Double = 0
    private(set) var pauses = 0
    private(set) var longestPause: TimeInterval = 0
    private(set) var fillers = 0
    private(set) var cue: String?
    private(set) var cueKind: CueKind = .script
    private(set) var report: RehearsalRecord?
    var useCamera = true

    enum CueKind { case script, pace, framing }

    @ObservationIgnored private(set) var position: Double = 0
    @ObservationIgnored private var matcher: ScriptMatcher
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var speakingSeconds: Double = 0
    @ObservationIgnored private var progressSamples: [(Date, Int)] = []
    @ObservationIgnored private var fillersInFinishedTasks = 0
    @ObservationIgnored private var fillersInTask = 0
    @ObservationIgnored private var silenceStart: Date?
    @ObservationIgnored private var hasSpoken = false
    @ObservationIgnored private let sentenceRanges: [Range<Int>]   // word index ranges
    @ObservationIgnored private let markers: [(word: Int, cue: String)]
    @ObservationIgnored let onFinish: (RehearsalRecord) -> Void

    var beamLevel: Double { voice.level }
    var highlightWord: Int { currentWord }
    var targetWPM: Double { Prefs.shared.calibratedWPM }

    init(script: Script, onFinish: @escaping (RehearsalRecord) -> Void) {
        self.script = script
        self.onFinish = onFinish
        text = script.fullText
        tokens = TextTokenizer.tokens(in: text)
        matcher = ScriptMatcher(words: tokens.map(\.norm))
        // Sentence boundaries as word ranges.
        var ranges: [Range<Int>] = []
        var wi = 0
        for s in TextTokenizer.sentences(in: text) {
            let ns = NSRange(s, in: text)
            let start = wi
            while wi < tokens.count && NSMaxRange(tokens[wi].range) <= NSMaxRange(ns) { wi += 1 }
            if wi > start { ranges.append(start..<wi) }
        }
        sentenceRanges = ranges
        // Delivery markers written in the script, like [pause] or [smile].
        var m: [(Int, String)] = []
        if let re = try? NSRegularExpression(pattern: #"\[(pause|slow|slow down|smile|breathe|emphasis|look up)\]"#, options: .caseInsensitive) {
            let ns = text as NSString
            for r in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let word = tokens.firstIndex { $0.range.location >= r.range.location } ?? tokens.count
                m.append((word, ns.substring(with: r.range(at: 1)).capitalized))
            }
        }
        markers = m
        voice.onUpdate = { [weak self] u in self?.handle(u) }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        report = nil
        elapsed = 0; pauses = 0; longestPause = 0; fillers = 0
        speakingSeconds = 0; fillersInFinishedTasks = 0; fillersInTask = 0
        hasSpoken = false; silenceStart = nil
        matcher = ScriptMatcher(words: tokens.map(\.norm))
        position = 0; currentWord = 0
        progressSamples = [(Date(), 0)]
        let p = Prefs.shared
        voice.setNoiseGate(enabled: p.noiseGateEnabled, dB: p.noiseGateDB)
        Task { await voice.start(locale: Locale(identifier: p.speechLocaleID), onDeviceOnly: p.onDeviceOnly, contextualStrings: []) }
        if useCamera { Task { await framing.start() } }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(0.25) }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        voice.stop()
        if let s = silenceStart, hasSpoken { closePause(Date().timeIntervalSince(s)) }
        let framingScore = framing.score
        framing.stop()
        let heard = matcher.heard
        let covered = tokens.isEmpty ? 0 : Double(heard.count) / Double(tokens.count)
        let missed = missedSentences(heard: heard, upTo: matcher.position).count
        let minutes = max(speakingSeconds, 1) / 60
        let record = RehearsalRecord(date: Date(), duration: elapsed,
                                     averageWPM: Double(heard.count) / minutes,
                                     pauses: pauses, longestPause: longestPause,
                                     fillers: fillersInFinishedTasks + fillersInTask,
                                     missedPhrases: missed, coverage: covered, framingScore: framingScore)
        report = record
        onFinish(record)
    }

    /// Sentences (before the last place reached) where most words were not heard.
    func missedSentences(heard: IndexSet, upTo end: Int) -> [String] {
        let ns = text as NSString
        return sentenceRanges.filter { $0.upperBound <= end }.compactMap { r in
            let hit = r.filter { heard.contains($0) }.count
            guard Double(hit) / Double(r.count) < 0.35 else { return nil }
            let a = tokens[r.lowerBound].range.location
            let b = NSMaxRange(tokens[r.upperBound - 1].range)
            return ns.substring(with: NSRange(location: a, length: b - a))
        }
    }

    var missedPhrases: [String] { missedSentences(heard: matcher.heard, upTo: matcher.position) }

    private func handle(_ u: SpeechStream.Update) {
        guard isRunning else { return }
        if u.newTask {
            matcher.beginNewTranscript()
            fillersInFinishedTasks += fillersInTask
            fillersInTask = 0
        }
        fillersInTask = FillerAnalyzer.fillerCount(inSpoken: u.words)
        fillers = fillersInFinishedTasks + fillersInTask
        if matcher.update(transcript: u.words) {
            position = Double(matcher.position)
            currentWord = matcher.position
            progressSamples.append((Date(), matcher.heard.count))
        }
    }

    private func tick(_ dt: Double) {
        guard isRunning else { return }
        elapsed += dt
        let now = Date()
        // Pauses: silence of 1.5 s or more after you started speaking.
        if voice.isSpeaking {
            hasSpoken = true
            speakingSeconds += dt
            if let s = silenceStart { closePause(now.timeIntervalSince(s)) }
            silenceStart = nil
        } else if hasSpoken {
            if silenceStart == nil { silenceStart = now }
        }
        // Pace over the last 20 seconds.
        progressSamples = progressSamples.filter { now.timeIntervalSince($0.0) < 20 }
        if let first = progressSamples.first, let last = progressSamples.last, last.0.timeIntervalSince(first.0) > 4 {
            rollingWPM = Double(last.1 - first.1) / last.0.timeIntervalSince(first.0) * 60
        }
        updateCue()
    }

    private func closePause(_ length: TimeInterval) {
        guard length >= 1.5 else { return }
        pauses += 1
        longestPause = max(longestPause, length)
    }

    private func updateCue() {
        // Framing first: it matters on camera.
        if useCamera, framing.isRunning, let c = framing.issue.cue {
            cue = c; cueKind = .framing; return
        }
        if rollingWPM > 0 && hasSpoken {
            if rollingWPM > targetWPM + 30 { cue = "Slow down a little"; cueKind = .pace; return }
            if rollingWPM < targetWPM - 40 && voice.isSpeaking { cue = "Pick up the pace"; cueKind = .pace; return }
        }
        // Look ahead: markers and breaks in the next few words.
        let ahead = currentWord..<min(currentWord + 12, tokens.count)
        if let m = markers.first(where: { ahead.contains($0.word) }) {
            cue = m.cue; cueKind = .script; return
        }
        if let s = sentenceRanges.first(where: { $0.contains(currentWord) }) {
            if s.count > 28 { cue = "Long sentence ahead: breathe at the comma"; cueKind = .script; return }
            if s.upperBound < tokens.count, ahead.contains(s.upperBound),
               isParagraphBreak(before: s.upperBound) {
                cue = "Pause after this line"; cueKind = .script; return
            }
        }
        cue = nil
    }

    private func isParagraphBreak(before word: Int) -> Bool {
        guard word > 0, word < tokens.count else { return false }
        let a = NSMaxRange(tokens[word - 1].range)
        let b = tokens[word].range.location
        guard b > a else { return false }
        return (text as NSString).substring(with: NSRange(location: a, length: b - a)).contains("\n")
    }

    // PrompterTextSource
    func advance(by dt: Double) {}
    func userScrolled(toWord w: Int) {
        matcher.jump(to: w)
        position = Double(w)
        currentWord = w
    }
}

struct RehearsalView: View {
    @State var session: RehearsalSession
    @State private var shownReport: RehearsalRecord?
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                cueBanner
                PrompterTextView(source: session, text: session.text, version: 0,
                                 config: .from(Prefs.shared, mode: .voice, fontScale: 1.3))
                    .background(Color.black)
            }
            .background(Color.black)
            Divider()
            sidebar.frame(width: 280)
        }
        .frame(minWidth: 820, minHeight: 480)
        .navigationTitle("Rehearse: \(session.script.title)")
        .onChange(of: session.report) { _, new in shownReport = new }
        .sheet(item: $shownReport) { r in
            RehearsalReportView(record: r, missed: session.missedPhrases, history: historyFor(session.script.id)) {
                dismissWindow()
            } again: {
                session.start()
            }
        }
        .onDisappear { session.stop() }
    }

    private func historyFor(_ id: UUID) -> [RehearsalRecord] {
        AppModel.shared.store.script(id: id)?.rehearsals ?? []
    }

    private var cueBanner: some View {
        HStack {
            Image(systemName: icon)
            Text(session.cue ?? (session.isRunning ? "Looking good. Keep going." : "Press Start, then read from the first word."))
            Spacer()
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(color.opacity(session.cue == nil ? 0.25 : 0.85))
        .animation(.easeInOut(duration: 0.2), value: session.cue)
    }

    private var icon: String {
        guard session.cue != nil else { return "checkmark.circle" }
        switch session.cueKind {
        case .framing: return "person.crop.square"
        case .pace: return "speedometer"
        case .script: return "text.bubble"
        }
    }

    private var color: Color {
        guard session.cue != nil else { return .green }
        switch session.cueKind {
        case .framing: return .purple
        case .pace: return .orange
        case .script: return .blue
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            if session.useCamera {
                ZStack {
                    if session.framing.isRunning {
                        CameraPreview(session: session.framing.session)
                    } else {
                        Rectangle().fill(Color.black.opacity(0.8))
                        Text(session.framing.errorMessage ?? "Camera starts with the rehearsal")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                }
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Toggle("Check my framing with the camera", isOn: $session.useCamera)
                .disabled(session.isRunning)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                stat("Time", formatTime(session.elapsed))
                stat("Pace", session.rollingWPM > 0 ? "\(Int(session.rollingWPM)) wpm" : "–")
                stat("Target pace", "\(Int(session.targetWPM)) wpm")
                stat("Pauses", "\(session.pauses)")
                stat("Fillers", "\(session.fillers)")
                stat("Progress", session.tokens.isEmpty ? "–" : "\(Int(Double(session.currentWord) / Double(session.tokens.count) * 100))%")
            }
            if let err = session.voice.errorMessage {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            Spacer()
            HStack {
                Waveform(levels: Array(session.voice.history.suffix(12)), active: session.isRunning)
                    .frame(width: 60, height: 16)
                Spacer()
                Button(session.isRunning ? "Finish" : "Start") {
                    session.isRunning ? session.stop() : session.start()
                }
                .keyboardShortcut(.space, modifiers: [])
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }

    private func stat(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).monospacedDigit().bold()
        }
    }
}

struct RehearsalReportView: View {
    let record: RehearsalRecord
    let missed: [String]
    let history: [RehearsalRecord]
    let close: () -> Void
    let again: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rehearsal report").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                row("Length", formatTime(record.duration))
                row("Average pace", "\(Int(record.averageWPM)) words per minute")
                row("Pauses", "\(record.pauses) (longest \(String(format: "%.1f", record.longestPause)) s)")
                row("Filler words", "\(record.fillers)")
                row("Script covered", "\(Int(record.coverage * 100))%")
                row("Skipped phrases", "\(record.missedPhrases)")
                if let f = record.framingScore { row("In good framing", "\(Int(f * 100))% of the time") }
            }
            if !missed.isEmpty {
                Text("Phrases you skipped").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(missed.prefix(12), id: \.self) { Text("“\($0)”").font(.callout).foregroundStyle(.secondary) }
                    }
                }
                .frame(maxHeight: 140)
            }
            if history.count > 1 {
                Text("Earlier runs").font(.headline)
                ForEach(history.suffix(5).reversed()) { h in
                    HStack {
                        Text(h.date, style: .date)
                        Spacer()
                        Text("\(Int(h.averageWPM)) wpm · \(h.fillers) fillers · \(Int(h.coverage * 100))%")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            HStack {
                Spacer()
                Button("Close") { dismiss(); close() }
                Button("Rehearse again") { dismiss(); again() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).bold() }
    }
}
