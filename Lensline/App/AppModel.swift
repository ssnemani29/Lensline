import AppKit
import Observation
import ServiceManagement
import SwiftUI

/// Owns the app's long-lived parts and connects them.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let prefs = Prefs.shared
    let store = ScriptStore()
    let captions = CaptionEngine()
    @ObservationIgnored let slides = PresentationBridge()
    @ObservationIgnored let camera = CameraMonitor()
    let prompter: PrompterController

    /// Script selected in the library window.
    var selectedScriptID: UUID?

    private init() {
        prompter = PrompterController(store: store, captions: captions, slidesBridge: slides)
        store.onScriptChanged = { [weak prompter] s in prompter?.scriptDidChange(s) }
        HotKeyCenter.shared.handler = { [weak self] action in self?.perform(action) }
        HotKeyCenter.shared.apply()
        camera.onChange = { [weak self] inUse in self?.cameraChanged(inUse) }
        updateCameraMonitor()
        observeCameraPrefs()
    }

    // MARK: Actions (shortcuts, menu, Siri, URLs)

    func perform(_ action: HotKeyAction) {
        let p = prompter
        switch action {
        case .togglePrompter: p.toggle()
        case .pauseResume: p.togglePause()
        case .speedUp: p.changeSpeed(by: 10)
        case .speedDown: p.changeSpeed(by: -10)
        case .scrollBack: p.moveLines(-1)
        case .scrollForward: p.moveLines(1)
        case .nextSlide: p.nextSlide()
        case .previousSlide: p.previousSlide()
        case .restart: p.restart()
        case .switchMode: p.cycleMode()
        case .toggleCaptions: p.toggleCaptions()
        case .toggleGhost: p.toggleGhost()
        }
    }

    func startPrompter(scriptID: UUID? = nil) {
        prompter.show(scriptID: scriptID)
    }

    /// lensline://start?script=<id>, stop, toggle, pause, resume, next, previous, restart
    func handle(url: URL) {
        guard url.scheme == "lensline" else { return }
        let command = url.host ?? url.pathComponents.dropFirst().first ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch command {
        case "start", "show":
            let id = query.first { $0.name == "script" }?.value.flatMap(UUID.init(uuidString:))
            startPrompter(scriptID: id)
        case "stop", "hide": prompter.hide()
        case "toggle": prompter.toggle()
        case "pause": if !prompter.isPaused { prompter.togglePause() }
        case "resume": if prompter.isPaused { prompter.togglePause() }
        case "next": prompter.nextSlide()
        case "previous": prompter.previousSlide()
        case "restart": prompter.restart()
        #if DEBUG
        case "hover":
            prompter.isHovering = true
            prompter.hint = query.first(where: { $0.name == "hint" })?.value
        case "snapshot":
            guard let path = query.first(where: { $0.name == "path" })?.value else { break }
            if let title = query.first(where: { $0.name == "window" })?.value {
                if let w = NSApp.windows.first(where: { $0.title.localizedCaseInsensitiveContains(title) && $0.isVisible }),
                   let v = w.contentView?.superview ?? w.contentView,
                   let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
            } else {
                prompter.debugSnapshot(to: path)
            }
        #endif
        default: break
        }
    }

    // MARK: Camera auto start / hide

    private func cameraChanged(_ inUse: Bool) {
        if inUse, prefs.cameraAutoStart, !prompter.isVisible {
            prompter.show()
            prompter.openedByCamera = true
        } else if !inUse, prefs.cameraAutoHide, prompter.isVisible {
            prompter.hide()
        }
    }

    private func updateCameraMonitor() {
        if prefs.cameraAutoStart || prefs.cameraAutoHide { camera.start() } else { camera.stop() }
    }

    private func observeCameraPrefs() {
        withObservationTracking {
            _ = prefs.cameraAutoStart; _ = prefs.cameraAutoHide
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.updateCameraMonitor()
                    self?.observeCameraPrefs()
                }
            }
        }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Lensline: launch at login change failed: \(error)")
            }
        }
    }

    // MARK: Library helpers

    func importFiles(_ urls: [URL], into folder: UUID?) -> [String] {
        var errors: [String] = []
        var last: Script?
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let r = try ScriptImporter.importFile(url)
                last = store.create(title: r.title, body: r.body, kind: r.kind, slides: r.slides, folderID: folder)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        if let last { selectedScriptID = last.id }
        return errors
    }

    func recordRehearsal(_ r: RehearsalRecord, for id: UUID) {
        store.updateQuietly(id) { s in
            s.rehearsals.append(r)
            if s.rehearsals.count > 20 { s.rehearsals.removeFirst(s.rehearsals.count - 20) }
        }
    }
}
