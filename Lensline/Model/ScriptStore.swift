import Foundation
import Observation

/// Holds every script and folder. Saves to Application Support as JSON.
/// Each edit is saved after a short delay, and at once when the app quits.
@MainActor
@Observable
final class ScriptStore {
    private(set) var scripts: [Script] = []
    private(set) var folders: [Folder] = []

    /// Days a deleted script stays in the Trash before it is removed.
    static let trashRetentionDays = 7

    @ObservationIgnored private var saveWork: DispatchWorkItem?
    /// Called after a script's text changes (the open prompter uses it to stay current).
    @ObservationIgnored var onScriptChanged: ((Script) -> Void)?
    @ObservationIgnored let fileURL: URL

    private struct Library: Codable {
        var scripts: [Script]
        var folders: [Folder]
    }

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lensline", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("library.json")
        load()
        purgeExpiredTrash()
        if scripts.isEmpty { seed() }
    }

    // MARK: Queries

    var activeScripts: [Script] { scripts.filter { $0.deletedAt == nil } }
    var trashedScripts: [Script] {
        scripts.filter { $0.deletedAt != nil }.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    func script(id: UUID?) -> Script? {
        guard let id else { return nil }
        return scripts.first { $0.id == id }
    }

    func scripts(in folder: UUID?, search: String) -> [Script] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return activeScripts
            .filter { folder == nil || $0.folderID == folder }
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.fullText.lowercased().contains(q) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: Script edits

    @discardableResult
    func create(title: String = "Untitled script", body: String = "", kind: ScriptKind = .plain,
                slides: [Slide] = [], folderID: UUID? = nil) -> Script {
        var s = Script(title: title, body: body, kind: kind, slides: slides, folderID: folderID)
        if kind == .presentation && slides.isEmpty {
            s.slides = [Slide(title: "Slide 1", notes: "")]
        }
        scripts.append(s)
        scheduleSave()
        return s
    }

    func update(_ id: UUID, _ change: (inout Script) -> Void) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        var copy = scripts[i]
        change(&copy)
        guard copy != scripts[i] else { return }
        copy.updatedAt = Date()
        scripts[i] = copy
        scheduleSave()
        onScriptChanged?(copy)
    }

    /// Changes data that is not an edit of the script itself (progress, history).
    func updateQuietly(_ id: UUID, _ change: (inout Script) -> Void) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        change(&scripts[i])
        scheduleSave()
    }

    func duplicate(_ id: UUID) {
        guard let s = script(id: id) else { return }
        var copy = s
        copy.id = UUID()
        copy.title = s.title + " copy"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.rehearsals = []
        copy.mastery = [:]
        scripts.append(copy)
        scheduleSave()
    }

    func moveToTrash(_ id: UUID) { updateQuietly(id) { $0.deletedAt = Date() } }
    func restore(_ id: UUID) { updateQuietly(id) { $0.deletedAt = nil } }

    func deletePermanently(_ id: UUID) {
        scripts.removeAll { $0.id == id }
        scheduleSave()
    }

    func emptyTrash() {
        scripts.removeAll { $0.deletedAt != nil }
        scheduleSave()
    }

    func purgeExpiredTrash(now: Date = Date()) {
        let limit = now.addingTimeInterval(-Double(Self.trashRetentionDays) * 86_400)
        let before = scripts.count
        scripts.removeAll { ($0.deletedAt ?? .distantFuture) < limit }
        if scripts.count != before { scheduleSave() }
    }

    // MARK: Folders

    @discardableResult
    func createFolder(name: String) -> Folder {
        let f = Folder(name: name)
        folders.append(f)
        scheduleSave()
        return f
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = name
        scheduleSave()
    }

    /// Removes the folder. Its scripts stay in the library, without a folder.
    func deleteFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        for i in scripts.indices where scripts[i].folderID == id { scripts[i].folderID = nil }
        scheduleSave()
    }

    func move(_ scriptID: UUID, to folderID: UUID?) { update(scriptID) { $0.folderID = folderID } }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let lib = try JSONDecoder.lensline.decode(Library.self, from: data)
            scripts = lib.scripts
            folders = lib.folders
        } catch {
            // Keep the unreadable file so no data is lost; start with an empty library.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            NSLog("Lensline: could not read library (\(error)); backed up to \(backup.path)")
        }
    }

    func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        do {
            let data = try JSONEncoder.lensline.encode(Library(scripts: scripts, folders: folders))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Lensline: save failed: \(error)")
        }
    }

    private func seed() {
        let folder = createFolder(name: "Getting started")
        create(title: "Welcome to Lensline", body: """
        Thanks for joining, everyone. Three quick updates before we open it up.

        First, the new onboarding is live, and setup time is down by half. Second, the beta moves to next Thursday, so there is time for one more round of testing.

        And last, thank you to everyone who sent feedback. Keep it coming. Okay, questions?
        """, folderID: folder.id)
        create(title: "Product demo deck", kind: .presentation, slides: [
            Slide(title: "Title", notes: "Hi everyone, and thanks for making the time today. I want to show you what we shipped this quarter."),
            Slide(title: "The problem", notes: "Most teams lose an hour a week to setup. That is time nobody gets back."),
            Slide(title: "The fix", notes: "Our new onboarding cuts that in half. Let me show you how it works."),
            Slide(title: "Questions", notes: "That is everything from me. What questions do you have?"),
        ], folderID: folder.id)
        saveNow()
    }
}

extension JSONEncoder {
    static var lensline: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var lensline: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
