import AppKit

/// Talks to Keynote and PowerPoint with AppleScript:
/// reads the slide on screen during a slideshow, and moves to the next or previous slide.
@MainActor
final class PresentationBridge {
    enum App: String, CaseIterable {
        case keynote = "com.apple.iWork.Keynote"
        case powerpoint = "com.microsoft.Powerpoint"
        var name: String { self == .keynote ? "Keynote" : "PowerPoint" }
    }

    private let queue = DispatchQueue(label: "lensline.applescript")
    private var timer: Timer?
    private var lastSlide: Int?
    private var onSlide: ((Int) -> Void)?
    private var polling = false

    static func isRunning(_ app: App) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.rawValue).isEmpty
    }

    /// The presentation app that is running, Keynote first.
    static var runningApp: App? { App.allCases.first(where: isRunning) }

    // MARK: Following the slideshow

    func startFollowing(_ handler: @escaping (Int) -> Void) {
        onSlide = handler
        lastSlide = nil
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stopFollowing() {
        timer?.invalidate()
        timer = nil
        onSlide = nil
        lastSlide = nil
    }

    private func poll() {
        guard !polling, let app = Self.runningApp else { return }
        polling = true
        let source = Self.currentSlideScript(app)
        queue.async { [weak self] in
            let n = Self.run(source)?.int32Value
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.polling = false
                    guard let n, n > 0 else { return }
                    let slide = Int(n)
                    if slide != self.lastSlide {
                        self.lastSlide = slide
                        self.onSlide?(slide)
                    }
                }
            }
        }
    }

    private static func currentSlideScript(_ app: App) -> String {
        switch app {
        case .keynote:
            return """
            tell application id "\(app.rawValue)"
                if playing then
                    return slide number of current slide of front document
                end if
            end tell
            return 0
            """
        case .powerpoint:
            return """
            tell application id "\(app.rawValue)"
                if (count of slide show windows) > 0 then
                    return slide index of slide of slide show view of slide show window 1
                end if
            end tell
            return 0
            """
        }
    }

    // MARK: Changing slides

    func next() { send(forward: true) }
    func previous() { send(forward: false) }

    private func send(forward: Bool) {
        guard let app = Self.runningApp else { return }
        let source: String
        switch app {
        case .keynote:
            source = """
            tell application id "\(app.rawValue)"
                if playing then \(forward ? "show next" : "show previous")
            end tell
            """
        case .powerpoint:
            source = """
            tell application id "\(app.rawValue)"
                if (count of slide show windows) > 0 then
                    go to \(forward ? "next" : "previous") slide slide show view of slide show window 1
                end if
            end tell
            """
        }
        queue.async { _ = Self.run(source) }
    }

    // MARK: Importing notes from an open presentation

    /// Reads every slide's presenter notes from the front Keynote document.
    func importFromKeynote() async -> (title: String, slides: [Slide])? {
        guard Self.isRunning(.keynote) else { return nil }
        let source = """
        tell application id "com.apple.iWork.Keynote"
            if (count of documents) = 0 then return ""
            set d to front document
            set out to name of d
            repeat with s in slides of d
                set t to ""
                try
                    set t to object text of default title item of s
                end try
                set out to out & (ASCII character 30) & t & (ASCII character 31) & (presenter notes of s)
            end repeat
            return out
        end tell
        """
        return await withCheckedContinuation { cont in
            queue.async {
                guard let s = Self.run(source)?.stringValue, !s.isEmpty else { cont.resume(returning: nil); return }
                var parts = s.components(separatedBy: "\u{1E}")
                let title = parts.removeFirst()
                let slides = parts.enumerated().map { i, p -> Slide in
                    let f = p.components(separatedBy: "\u{1F}")
                    let t = f.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return Slide(title: t.isEmpty ? "Slide \(i + 1)" : t, notes: f.count > 1 ? f[1] : "")
                }
                cont.resume(returning: (title, slides))
            }
        }
    }

    nonisolated private static func run(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error { NSLog("Lensline AppleScript: \(error)") ; return nil }
        return result
    }
}
