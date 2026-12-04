import AppIntents

/// Siri and Shortcuts actions. They run inside the app, without opening the editor.
struct StartPrompterIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Prompter"
    static let description = IntentDescription("Opens the current script in the notch.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.startPrompter()
        return .result()
    }
}

struct StopPrompterIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Prompter"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.prompter.hide()
        return .result()
    }
}

struct PausePrompterIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Prompter"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let p = AppModel.shared.prompter
        if p.isVisible && !p.isPaused { p.togglePause() }
        return .result()
    }
}

struct ResumePrompterIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Prompter"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let p = AppModel.shared.prompter
        if p.isVisible && p.isPaused { p.togglePause() }
        return .result()
    }
}

struct NextSlideIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Slide"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.prompter.nextSlide()
        return .result()
    }
}

struct PreviousSlideIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Slide"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.prompter.previousSlide()
        return .result()
    }
}

struct LenslineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartPrompterIntent(), phrases: ["Start \(.applicationName)", "Open \(.applicationName) prompter"],
                    shortTitle: "Start Prompter", systemImageName: "play.fill")
        AppShortcut(intent: StopPrompterIntent(), phrases: ["Stop \(.applicationName)", "Hide \(.applicationName)"],
                    shortTitle: "Stop Prompter", systemImageName: "stop.fill")
        AppShortcut(intent: PausePrompterIntent(), phrases: ["Pause \(.applicationName)"],
                    shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(intent: ResumePrompterIntent(), phrases: ["Resume \(.applicationName)"],
                    shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: NextSlideIntent(), phrases: ["Next slide in \(.applicationName)"],
                    shortTitle: "Next Slide", systemImageName: "chevron.right")
        AppShortcut(intent: PreviousSlideIntent(), phrases: ["Previous slide in \(.applicationName)"],
                    shortTitle: "Previous Slide", systemImageName: "chevron.left")
    }
}
