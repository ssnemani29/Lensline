import Foundation

enum ScriptKind: String, Codable, CaseIterable, Identifiable {
    case plain
    case presentation

    var id: String { rawValue }
    var label: String { self == .plain ? "Script" : "Slide notes" }
}

struct Slide: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var notes: String
}

struct Folder: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
}

/// Progress of one passage in Memorize mode.
struct PassageMastery: Codable, Hashable {
    var bestScore: Double = 0      // 0...1
    var attempts: Int = 0
    var lastPracticed: Date?
}

struct RehearsalRecord: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    var duration: TimeInterval
    var averageWPM: Double
    var pauses: Int
    var longestPause: TimeInterval
    var fillers: Int
    var missedPhrases: Int
    var coverage: Double           // share of script words heard, 0...1
    var framingScore: Double?      // share of time in frame, 0...1
}

struct Script: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var body: String
    var kind: ScriptKind = .plain
    var slides: [Slide] = []
    var folderID: UUID?
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    /// Target length of the talk, in seconds. Drives the timer and pace indicator.
    var targetDuration: TimeInterval?
    var mastery: [Int: PassageMastery] = [:]
    var rehearsals: [RehearsalRecord] = []

    init(title: String, body: String = "", kind: ScriptKind = .plain, slides: [Slide] = [], folderID: UUID? = nil) {
        self.title = title
        self.body = body
        self.kind = kind
        self.slides = slides
        self.folderID = folderID
    }

    // Tolerant decoding so library files from older builds still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        kind = try c.decodeIfPresent(ScriptKind.self, forKey: .kind) ?? .plain
        slides = try c.decodeIfPresent([Slide].self, forKey: .slides) ?? []
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        targetDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .targetDuration)
        mastery = try c.decodeIfPresent([Int: PassageMastery].self, forKey: .mastery) ?? [:]
        rehearsals = try c.decodeIfPresent([RehearsalRecord].self, forKey: .rehearsals) ?? []
    }

    /// All words the speaker reads, in order. For slide decks: every slide's notes.
    var fullText: String {
        switch kind {
        case .plain: return body
        case .presentation: return slides.map(\.notes).joined(separator: "\n\n")
        }
    }

    var wordCount: Int { TextTokenizer.wordCount(fullText) }

    var preview: String {
        let t = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(t.prefix(140)).replacingOccurrences(of: "\n", with: " ")
    }

    /// Text shown in the prompter for one slide (or the whole body for plain scripts).
    func prompterText(slide index: Int) -> String {
        switch kind {
        case .plain: return body
        case .presentation:
            guard slides.indices.contains(index) else { return "" }
            return slides[index].notes
        }
    }
}
