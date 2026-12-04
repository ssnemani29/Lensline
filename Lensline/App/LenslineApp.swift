import SwiftUI

@main
struct LenslineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        Window("Lensline", id: "library") {
            LibraryView()
                .environment(model)
                .onOpenURL { model.handle(url: $0) }
        }
        .defaultSize(width: 1040, height: 680)
        .commands { AppCommands(model: model) }

        WindowGroup("Rehearse", id: "rehearse", for: UUID.self) { $id in
            if let id, let script = model.store.script(id: id) {
                RehearsalView(session: RehearsalSession(script: script) { record in
                    model.recordRehearsal(record, for: id)
                })
            } else {
                Text("This script is no longer in the library.").padding(40)
            }
        }
        .defaultSize(width: 980, height: 600)

        WindowGroup("Memorize", id: "memorize", for: UUID.self) { $id in
            if let id, let script = model.store.script(id: id) {
                MemorizeView(session: MemorizeSession(script: script), store: model.store)
            } else {
                Text("This script is no longer in the library.").padding(40)
            }
        }
        .defaultSize(width: 980, height: 600)

        Window("Welcome to Lensline", id: "onboarding") {
            OnboardingView().environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView().environment(model)
        }

        MenuBarExtra {
            StatusMenu().environment(model)
        } label: {
            Image(systemName: model.prompter.isVisible ? "text.bubble.fill" : "text.bubble")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppModel.shared
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            var files: [URL] = []
            for url in urls {
                if url.isFileURL { files.append(url) } else { AppModel.shared.handle(url: url) }
            }
            if !files.isEmpty {
                let errors = AppModel.shared.importFiles(files, into: nil)
                if !errors.isEmpty { showImportErrors(errors) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.store.saveNow()
            AppModel.shared.prompter.hide()
        }
    }
}

@MainActor
func showImportErrors(_ errors: [String]) {
    let a = NSAlert()
    a.messageText = errors.count == 1 ? "A file could not be imported" : "Some files could not be imported"
    a.informativeText = errors.joined(separator: "\n")
    a.runModal()
}

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Script") { newScript(.plain) }.keyboardShortcut("n")
            Button("New Slide Notes") { newScript(.presentation) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Folder") { _ = model.store.createFolder(name: "New folder") }.keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Import…") { ImportPanel.run(model: model) }.keyboardShortcut("o")
            Button("Import from Keynote") {
                Task {
                    if let r = await model.slides.importFromKeynote() {
                        let s = model.store.create(title: r.title, kind: .presentation, slides: r.slides)
                        model.selectedScriptID = s.id
                    } else {
                        NSSound.beep()
                    }
                }
            }
            Button("Export…") {
                if let s = model.store.script(id: model.selectedScriptID) { ScriptExporter.export(s) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(model.selectedScriptID == nil)
        }
        CommandMenu("Prompter") {
            Button(model.prompter.isVisible ? "Hide Prompter" : "Start Prompter") {
                model.prompter.isVisible ? model.prompter.hide() : model.startPrompter(scriptID: model.selectedScriptID)
            }
            .keyboardShortcut(.return, modifiers: .command)
            Button(model.prompter.isPaused ? "Resume" : "Pause") { model.prompter.togglePause() }
                .disabled(!model.prompter.isVisible)
            Button("Start Script Again") { model.prompter.restart() }.disabled(!model.prompter.isVisible)
            Divider()
            Picker("Scroll Mode", selection: Binding(get: { model.prefs.mode }, set: { model.prompter.setMode($0) })) {
                ForEach(ScrollMode.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Ghost Mode", isOn: Binding(get: { model.prefs.ghostMode }, set: { model.prefs.ghostMode = $0 }))
            Toggle("Live Captions", isOn: Binding(get: { model.prefs.captionsEnabled }, set: { model.prefs.captionsEnabled = $0 }))
            Divider()
            Button("Rehearse…") { if let id = model.selectedScriptID { openWindow(id: "rehearse", value: id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedScriptID == nil)
            Button("Memorize…") { if let id = model.selectedScriptID { openWindow(id: "memorize", value: id) } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(model.selectedScriptID == nil)
        }
        CommandGroup(after: .help) {
            Button("Show Welcome Guide") { openWindow(id: "onboarding") }
        }
    }

    private func newScript(_ kind: ScriptKind) {
        let s = model.store.create(title: kind == .plain ? "Untitled script" : "Untitled slides", kind: kind)
        model.selectedScriptID = s.id
        openWindow(id: "library")
    }
}

enum ImportPanel {
    @MainActor
    static func run(model: AppModel, folder: UUID? = nil) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = ScriptImporter.allowedTypes
        p.message = "Choose TXT, Markdown, Word, PDF, RTF or PowerPoint files."
        guard p.runModal() == .OK else { return }
        let errors = model.importFiles(p.urls, into: folder)
        if !errors.isEmpty { showImportErrors(errors) }
    }
}

/// The menu bar menu.
struct StatusMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let p = model.prompter
        let toggle = HotKeyCenter.shared.bindings[.togglePrompter]?.display ?? ""
        Button(p.isVisible ? "Hide Prompter  \(toggle)" : "Start Prompter  \(toggle)") {
            p.isVisible ? p.hide() : model.startPrompter()
        }
        if p.isVisible {
            Button(p.isPaused ? "Resume" : "Pause") { p.togglePause() }
            if p.slideCount > 0 {
                Button("Next Slide") { p.nextSlide() }
                Button("Previous Slide") { p.previousSlide() }
            }
        }
        Menu("Script") {
            ForEach(model.store.activeScripts.sorted { $0.updatedAt > $1.updatedAt }.prefix(15)) { s in
                Button {
                    model.prefs.currentScriptID = s.id.uuidString
                    if p.isVisible { p.show(scriptID: s.id) }
                } label: {
                    if model.prefs.currentScriptID == s.id.uuidString { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
            }
        }
        Menu("Scroll Mode") {
            ForEach(ScrollMode.allCases) { m in
                Button { p.setMode(m) } label: {
                    if model.prefs.mode == m { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                }
            }
        }
        Toggle("Ghost Mode", isOn: Binding(get: { model.prefs.ghostMode }, set: { model.prefs.ghostMode = $0 }))
        Toggle("Live Captions", isOn: Binding(get: { model.prefs.captionsEnabled }, set: { model.prefs.captionsEnabled = $0 }))
        Divider()
        Button("Open Library") {
            openWindow(id: "library")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Settings…") {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit Lensline") { NSApp.terminate(nil) }
    }
}
