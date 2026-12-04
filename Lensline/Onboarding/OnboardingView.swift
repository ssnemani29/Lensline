import AVFoundation
import Speech
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var page = 0
    private let pages = 5

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: WelcomePage()
                case 1: PermissionsPage()
                case 2: ShortcutPage()
                case 3: PacePage()
                default: DonePage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            .id(page)

            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<pages, id: \.self) { i in
                        Circle().fill(i == page ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if page > 0 { Button("Back") { withAnimation { page -= 1 } } }
                Button(page == pages - 1 ? "Start Using Lensline" : "Continue") {
                    if page == pages - 1 {
                        model.prefs.hasOnboarded = true
                        dismissWindow(id: "onboarding")
                    } else {
                        withAnimation(.snappy) { page += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 640, height: 520)
    }
}

private struct WelcomePage: View {
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 22) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [.indigo.opacity(0.6), .teal.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 420, height: 200)
                NotchShape(topRadius: 6, bottomRadius: 16)
                    .fill(Color.black)
                    .frame(width: expanded ? 300 : 90, height: expanded ? 86 : 18)
                    .overlay(alignment: .bottom) {
                        if expanded {
                            Text("Thanks for joining, everyone. Three quick updates before we open it up.")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white).padding(.horizontal, 18).padding(.bottom, 12)
                                .transition(.opacity)
                        }
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .onAppear {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.7).delay(0.4)) { expanded = true }
            }
            Text("Look at them. Not your notes.").font(.largeTitle.bold())
            Text("Lensline puts your script right under the camera, in the notch. It follows your voice word by word, so you can read every line and still look people in the eye.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
        }
    }
}

private struct PermissionsPage: View {
    @State private var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var speech = SFSpeechRecognizer.authorizationStatus()
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Let Lensline listen").font(.title.bold())
            Text("Your voice and scripts stay on this Mac.").foregroundStyle(.secondary)
            row("Microphone", "Hears you so the script can follow.", "mic.fill", mic == .authorized, mic == .denied || mic == .restricted) {
                Task { _ = await SpeechStream.requestMicrophoneAccess(); mic = AVCaptureDevice.authorizationStatus(for: .audio) }
            } settings: { open("Privacy_Microphone") }
            row("Speech Recognition", "Turns your speech into words on this Mac.", "waveform", speech == .authorized, speech == .denied || speech == .restricted) {
                Task { _ = await SpeechStream.requestSpeechAccess(); speech = SFSpeechRecognizer.authorizationStatus() }
            } settings: { open("Privacy_SpeechRecognition") }
            row("Camera (optional)", "Rehearsal Coach checks your framing.", "camera.fill", camera == .authorized, camera == .denied || camera == .restricted) {
                Task { _ = await AVCaptureDevice.requestAccess(for: .video); camera = AVCaptureDevice.authorizationStatus(for: .video) }
            } settings: { open("Privacy_Camera") }
            Text("Live captions ask for Screen & System Audio Recording the first time you turn them on. Slide notes ask to control Keynote or PowerPoint.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    private func row(_ title: String, _ detail: String, _ icon: String, _ granted: Bool, _ denied: Bool,
                     request: @escaping () -> Void, settings: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 34).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if denied {
                Button("Open Settings", action: settings)
            } else {
                Button("Allow", action: request).buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }
}

private struct ShortcutPage: View {
    @Environment(AppModel.self) private var model
    @State private var sawOpen = false

    var body: some View {
        let combo = HotKeyCenter.shared.bindings[.togglePrompter]?.display ?? "⌘⇧Space"
        VStack(spacing: 20) {
            Text("Open it from any app").font(.title.bold())
            HStack(spacing: 8) {
                ForEach(Array(combo.map(String.init).joinedKeyCaps().enumerated()), id: \.offset) { _, k in
                    Text(k).font(.system(size: 26, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
                }
            }
            Text(sawOpen ? "That's it. Read the text in the notch out loud: it follows you. Press the shortcut again to hide it."
                         : "Press the shortcut now. The prompter opens in the notch.")
                .multilineTextAlignment(.center).foregroundStyle(sawOpen ? .green : .secondary).frame(maxWidth: 440)
            if sawOpen { Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green) }
        }
        .onChange(of: model.prompter.isVisible) { _, v in if v { withAnimation { sawOpen = true } } }
    }
}

private extension Array where Element == String {
    /// "⌘⇧Space" -> ["⌘", "⇧", "Space"]
    func joinedKeyCaps() -> [String] {
        var out: [String] = []
        var word = ""
        for c in self {
            if "⌘⇧⌥⌃".contains(c) { if !word.isEmpty { out.append(word); word = "" }; out.append(c) } else { word += c }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }
}

private struct PacePage: View {
    @Environment(AppModel.self) private var model
    @State private var voice = VoiceInput()
    @State private var words = 0
    @State private var firstWordAt: Date?
    @State private var lastWordAt: Date?
    @State private var running = false
    @State private var result: Double?
    @State private var prior: [String] = []
    @State private var current: [String] = []

    static let passage = "Good morning, everyone. Today I want to share three ideas that changed how our team works. First, we write things down before we meet. Second, we keep meetings short and decide something every time. Third, we celebrate small wins, because small wins add up to big ones."

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Find your pace").font(.title.bold())
            Text("Press Start and read this out loud at your normal speed.").foregroundStyle(.secondary)
            Text(Self.passage).font(.system(size: 17, weight: .medium)).lineSpacing(5)
                .padding(16).background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
            HStack {
                Button(running ? "Done" : "Start") { running ? finish() : start() }.buttonStyle(.borderedProminent)
                Waveform(levels: Array(voice.history.suffix(14)), active: running).frame(width: 70, height: 18)
                Text("\(words) words heard").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if let result {
                    Text("\(Int(result)) words per minute").font(.title3.bold()).foregroundStyle(.green)
                }
            }
            if let e = voice.errorMessage { Text(e).font(.caption).foregroundStyle(.red) }
            Text("Lensline uses this for auto-scroll speed, read-time estimates and the pace coach. Change it any time in Settings.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .onDisappear { voice.stop() }
    }

    private func start() {
        words = 0; firstWordAt = nil; lastWordAt = nil; result = nil; prior = []; current = []
        running = true
        voice.onUpdate = { u in
            if u.newTask { prior += current; current = [] }
            current = u.words
            let n = prior.count + current.count
            if n > words {
                if firstWordAt == nil { firstWordAt = Date() }
                lastWordAt = Date()
                words = n
            }
            let total = TextTokenizer.wordCount(Self.passage)
            if words >= total - 2 { finish() }
        }
        Task { await voice.start(locale: Locale(identifier: model.prefs.speechLocaleID), onDeviceOnly: model.prefs.onDeviceOnly, contextualStrings: []) }
    }

    private func finish() {
        guard running else { return }
        running = false
        voice.stop()
        guard let a = firstWordAt, let b = lastWordAt, b.timeIntervalSince(a) > 3, words > 8 else { return }
        let wpm = Double(words - 1) / b.timeIntervalSince(a) * 60
        let clamped = min(max(wpm, 80), 240)
        result = clamped
        model.prefs.calibratedWPM = clamped.rounded()
        model.prefs.autoSpeedWPM = clamped.rounded()
    }
}

private struct DonePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You're ready").font(.title.bold())
            tip("text.alignleft", "Write or import a script", "Paste text, or drop TXT, Markdown, Word, PDF or PowerPoint files into the library.")
            tip("waveform", "Read it out loud", "Skip a sentence and Lensline finds you. Stop to think and it waits.")
            tip("eye.slash", "Turn on Ghost Mode", "The prompter stays out of most screen shares and recordings.")
            tip("wand.and.stars", "Polish, rehearse, memorize", "Clean up your draft, practice with the coach, then learn it by heart.")
            tip("menubar.rectangle", "Find it in the menu bar", "Pick a script, change modes and open settings from there.")
            Spacer()
        }
    }

    private func tip(_ icon: String, _ t: String, _ d: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).frame(width: 28).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) { Text(t).font(.headline); Text(d).foregroundStyle(.secondary) }
        }
    }
}
