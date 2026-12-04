import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case all
    case folder(UUID)
    case trash
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var sidebar: SidebarItem? = .all
    @State private var search = ""
    @State private var renaming: Folder?
    @State private var renameText = ""
    @State private var importErrors: [String] = []

    private var store: ScriptStore { model.store }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            sidebarList
                .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } content: {
            Group {
                if sidebar == .trash { TrashList() } else { scriptList }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            if sidebar != .trash, let id = model.selectedScriptID, let s = store.script(id: id), s.deletedAt == nil {
                ScriptEditorView(scriptID: id).id(id)
            } else {
                ContentUnavailableView("No script selected", systemImage: "text.alignleft",
                                       description: Text("Choose a script, or press ⌘N to write a new one."))
            }
        }
        .onAppear {
            if !model.prefs.hasOnboarded { openWindow(id: "onboarding") }
            if model.selectedScriptID == nil {
                model.selectedScriptID = store.activeScripts.sorted { $0.updatedAt > $1.updatedAt }.first?.id
            }
        }
        .alert("Rename folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { if let f = renaming { store.renameFolder(f.id, to: renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    // MARK: Sidebar

    private var sidebarList: some View {
        List(selection: $sidebar) {
            Section("Library") {
                Label("All Scripts", systemImage: "doc.text").tag(SidebarItem.all)
                    .badge(store.activeScripts.count)
            }
            Section("Folders") {
                ForEach(store.folders) { f in
                    Label(f.name, systemImage: "folder")
                        .tag(SidebarItem.folder(f.id))
                        .badge(store.activeScripts.filter { $0.folderID == f.id }.count)
                        .dropDestination(for: String.self) { items, _ in
                            for s in items { if let id = UUID(uuidString: s) { store.move(id, to: f.id) } }
                            return true
                        }
                        .contextMenu {
                            Button("Rename…") { renameText = f.name; renaming = f }
                            Button("Delete Folder", role: .destructive) {
                                if sidebar == .folder(f.id) { sidebar = .all }
                                store.deleteFolder(f.id)
                            }
                        }
                }
            }
            Section {
                Label("Trash", systemImage: "trash").tag(SidebarItem.trash)
                    .badge(store.trashedScripts.count)
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    let f = store.createFolder(name: "New folder")
                    sidebar = .folder(f.id)
                    renameText = f.name
                    renaming = f
                } label: { Label("New Folder", systemImage: "folder.badge.plus") }
            }
        }
    }

    // MARK: Script list

    private var currentFolder: UUID? {
        if case .folder(let id) = sidebar { return id }
        return nil
    }

    private var scriptList: some View {
        @Bindable var model = model
        let items = store.scripts(in: currentFolder, search: search)
        return List(selection: $model.selectedScriptID) {
            ForEach(items) { s in
                ScriptRow(script: s)
                    .tag(s.id)
                    .draggable(s.id.uuidString)
                    .contextMenu { rowMenu(s) }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search scripts")
        .overlay {
            if items.isEmpty {
                ContentUnavailableView(search.isEmpty ? "No scripts" : "No results", systemImage: "doc.text",
                                       description: Text(search.isEmpty ? "Press ⌘N, or drop TXT, Markdown, Word, PDF or PowerPoint files here." : ""))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let errors = model.importFiles(urls, into: currentFolder)
            if !errors.isEmpty { showImportErrors(errors) }
            return true
        }
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("New Script") { new(.plain) }
                    Button("New Slide Notes") { new(.presentation) }
                    Divider()
                    Button("Import File…") { ImportPanel.run(model: model, folder: currentFolder) }
                    Button("Import from Keynote") { importKeynote() }
                } label: {
                    Label("New", systemImage: "square.and.pencil")
                } primaryAction: {
                    new(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func rowMenu(_ s: Script) -> some View {
        Button("Start Prompter") { model.startPrompter(scriptID: s.id) }
        Button("Rehearse…") { openWindow(id: "rehearse", value: s.id) }
        Button("Memorize…") { openWindow(id: "memorize", value: s.id) }
        Divider()
        Button("Duplicate") { store.duplicate(s.id) }
        Menu("Move to Folder") {
            Button("No Folder") { store.move(s.id, to: nil) }
            ForEach(store.folders) { f in Button(f.name) { store.move(s.id, to: f.id) } }
        }
        Button("Export…") { ScriptExporter.export(s) }
        Divider()
        Button("Move to Trash", role: .destructive) {
            if model.selectedScriptID == s.id { model.selectedScriptID = nil }
            store.moveToTrash(s.id)
        }
    }

    private func new(_ kind: ScriptKind) {
        let s = store.create(title: kind == .plain ? "Untitled script" : "Untitled slides", kind: kind, folderID: currentFolder)
        search = ""
        model.selectedScriptID = s.id
    }

    private func importKeynote() {
        Task {
            if let r = await model.slides.importFromKeynote() {
                let s = store.create(title: r.title, kind: .presentation, slides: r.slides, folderID: currentFolder)
                model.selectedScriptID = s.id
            } else {
                showImportErrors(["Open a presentation in Keynote first. Lensline also needs Automation access to Keynote."])
            }
        }
    }
}

struct ScriptRow: View {
    let script: Script

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                if script.kind == .presentation { Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary) }
                Text(script.title).font(.headline).lineLimit(1)
            }
            Text(script.preview.isEmpty ? "Empty" : script.preview)
                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: 6) {
                Text(script.updatedAt, format: .dateTime.month().day().hour().minute())
                Text("·")
                Text("\(script.wordCount) words")
                if script.kind == .presentation { Text("· \(script.slides.count) slides") }
            }
            .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

struct TrashList: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEmpty = false

    var body: some View {
        let items = model.store.trashedScripts
        List {
            Section {
                ForEach(items) { s in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(s.title).font(.headline)
                            if let d = s.deletedAt {
                                let left = max(0, ScriptStore.trashRetentionDays - (Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0))
                                Text("Deleted \(d.formatted(.relative(presentation: .named))) · removed in \(left) day\(left == 1 ? "" : "s")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Restore") { model.store.restore(s.id) }
                    }
                    .contextMenu {
                        Button("Restore") { model.store.restore(s.id) }
                        Button("Delete Permanently", role: .destructive) { model.store.deletePermanently(s.id) }
                    }
                }
            } footer: {
                Text("Scripts in the Trash are removed after \(ScriptStore.trashRetentionDays) days.")
            }
        }
        .overlay { if items.isEmpty { ContentUnavailableView("Trash is empty", systemImage: "trash") } }
        .toolbar {
            Button("Empty Trash") { confirmEmpty = true }.disabled(items.isEmpty)
        }
        .confirmationDialog("Delete \(items.count) script\(items.count == 1 ? "" : "s") permanently? You cannot undo this.",
                            isPresented: $confirmEmpty) {
            Button("Empty Trash", role: .destructive) { model.store.emptyTrash() }
        }
    }
}
