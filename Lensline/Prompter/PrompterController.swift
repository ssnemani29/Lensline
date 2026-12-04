import AppKit
import Observation
import SwiftUI

/// Lets the controller ask the text view about lines (which only the view knows).
@MainActor
protocol PrompterLayout: AnyObject {
    func wordIndex(movingLines lines: Int, from word: Int) -> Int
}

enum PaceState: Equatable {
    case none, ahead, onPace, behind
    var label: String {
        switch self {
        case .none: return ""
        case .ahead: return "Ahead"
        case .onPace: return "On pace"
        case .behind: return "Behind"
        }
    }
}

/// Runs a prompter session: the panel, the script, the place in it, and the scroll mode.
@MainActor
@Observable
final class PrompterController {
    let prefs = Prefs.shared
    let voice = VoiceInput()
    @ObservationIgnored private let store: ScriptStore
    @ObservationIgnored let captions: CaptionEngine
    @ObservationIgnored let slidesBridge: PresentationBridge

    // MARK: Observed state (drives the SwiftUI part of the panel)
    private(set) var isVisible = false
    /// False while the open animation starts and while the panel closes.
    private(set) var isExpanded = false
    private(set) var script: Script?
    private(set) var slideIndex = 0
    private(set) var text = ""
    private(set) var tokens: [Token] = []
    /// Bumped when the text changes, so the text view lays it out again.
    private(set) var textVersion = 0
    /// Whole-word place, for highlighting.
    private(set) var currentWord = 0
    private(set) var isPaused = false
    private(set) var countdown: Int?
    private(set) var elapsed: TimeInterval = 0
    private(set) var pace: PaceState = .none
    private(set) var toast: String?
    var isHovering = false { didSet { if !isHovering { hint = nil } } }
    /// Label for the icon under the pointer. macOS tooltips do not show in an inactive app, so the panel draws its own.
    var hint: String?
    private(set) var geometry: NotchGeometry?

    /// Exact place as a word index with a fraction. Read by the text view every frame; not observed.
    @ObservationIgnored private(set) var position: Double = 0
    @ObservationIgnored weak var layout: PrompterLayout?
    @ObservationIgnored private var matcher = ScriptMatcher(words: [])
    @ObservationIgnored private var panel: PrompterPanel?
    @ObservationIgnored private var host: NSHostingView<AnyView>?
    @ObservationIgnored private var secondTimer: Timer?
    @ObservationIgnored private var countdownTimer: Timer?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var hideWork: DispatchWorkItem?
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var savedPlaces: [UUID: (slide: Int, word: Int)] = [:]
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// Set by the app: true when the camera turned the prompter on.
    @ObservationIgnored var openedByCamera = false

    /// Height of the text area, below the notch.
    var contentHeight: CGFloat { CGFloat(prefs.panelHeight) }
    var captionsHeight: CGFloat { prefs.captionsEnabled ? 46 : 0 }

    init(store: ScriptStore, captions: CaptionEngine, slidesBridge: PresentationBridge) {
        self.store = store
        self.captions = captions
        self.slidesBridge = slidesBridge
        voice.onUpdate = { [weak self] u in self?.handleSpeech(u) }
        observePrefs()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutPanel() }
        }
    }

    // MARK: Show / hide

    func toggle() { isVisible ? hide() : show() }

    func show(scriptID: UUID? = nil) {
        hideWork?.cancel()
        let id = scriptID ?? UUID(uuidString: prefs.currentScriptID)
        let chosen = store.script(id: id).flatMap { $0.deletedAt == nil ? $0 : nil } ?? store.activeScripts.sorted { $0.updatedAt > $1.updatedAt }.first
        guard let chosen else {
            NSSound.beep()
            return
        }
        prefs.currentScriptID = chosen.id.uuidString
        if isVisible, script?.id == chosen.id { return }
        if isVisible { savePlace() }
        load(script: chosen)

        ensurePanel()
        layoutPanel()
        panel?.setGhost(prefs.ghostMode)
        panel?.orderFrontRegardless()
        let wasVisible = isVisible
        isVisible = true
        lastActivity = Date()
        if !wasVisible {
            isExpanded = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(self.openAnimation) { self.isExpanded = true }
            }
            elapsed = 0
            HotKeyCenter.shared.setReadingKeysActive(true)
            startSecondTimer()
            appliedCaptionConfig = captionConfigKey
            if prefs.captionsEnabled { captions.start(localeID: prefs.captionLocaleID) }
        }
        beginReading()
    }

    func hide() {
        guard isVisible else { return }
        savePlace()
        voice.stop()
        countdownTimer?.invalidate()
        countdown = nil
        secondTimer?.invalidate()
        slidesBridge.stopFollowing()
        captions.stop()
        HotKeyCenter.shared.setReadingKeysActive(false)
        openedByCamera = false
        withAnimation(closeAnimation) { isExpanded = false }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.panel?.orderOut(nil)
                self?.isVisible = false
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.2 : 0.4), execute: work)
    }

    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var openAnimation: Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.72) }
    private var closeAnimation: Animation { reduceMotion ? .easeIn(duration: 0.18) : .spring(response: 0.35, dampingFraction: 0.9) }

    // MARK: Script and slides

    private func load(script s: Script) {
        script = s
        let place = savedPlaces[s.id]
        slideIndex = s.kind == .presentation ? min(place?.slide ?? 0, max(s.slides.count - 1, 0)) : 0
        setText(s.prompterText(slide: slideIndex), word: place?.word ?? 0)
    }

    private func setText(_ t: String, word: Int) {
        text = t
        tokens = TextTokenizer.tokens(in: t)
        let w = min(max(word, 0), tokens.count)
        matcher = ScriptMatcher(words: tokens.map(\.norm), position: w)
        position = Double(w)
        currentWord = w
        textVersion += 1
    }

    /// Called when the script is edited while the prompter is open.
    func scriptDidChange(_ s: Script) {
        guard isVisible, script?.id == s.id else { return }
        script = s
        let newText = s.prompterText(slide: min(slideIndex, max(s.slides.count - 1, 0)))
        if newText != text { setText(newText, word: currentWord) }
    }

    private func savePlace() {
        guard let s = script else { return }
        savedPlaces[s.id] = (slideIndex, currentWord)
    }

    var slideCount: Int { script?.kind == .presentation ? (script?.slides.count ?? 0) : 0 }

    var slideTitle: String? {
        guard let s = script, s.kind == .presentation, s.slides.indices.contains(slideIndex) else { return nil }
        return s.slides[slideIndex].title
    }

    /// Moves to a slide. `fromApp` is true when Keynote or PowerPoint changed the slide.
    func goToSlide(_ index: Int, fromApp: Bool = false) {
        guard let s = script, s.kind == .presentation, s.slides.indices.contains(index) else { return }
        guard index != slideIndex else { return }
        let forward = index > slideIndex
        slideIndex = index
        setText(s.prompterText(slide: index), word: 0)
        if !fromApp && prefs.controlPresentationApp {
            forward ? slidesBridge.next() : slidesBridge.previous()
        }
        noteActivity()
        flash("Slide \(index + 1) of \(s.slides.count)")
    }

    func nextSlide() { goToSlide(slideIndex + 1) }
    func previousSlide() { goToSlide(slideIndex - 1) }

    // MARK: Reading

    private func beginReading() {
        countdownTimer?.invalidate()
        voice.stop()
        if prefs.startDelay > 0 {
            countdown = prefs.startDelay
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, let c = self.countdown else { t.invalidate(); return }
                    if c <= 1 {
                        t.invalidate()
                        self.countdown = nil
                        self.startMode()
                    } else {
                        self.countdown = c - 1
                    }
                }
            }
        } else {
            countdown = nil
            startMode()
        }
        if script?.kind == .presentation && prefs.followPresentationApp {
            slidesBridge.startFollowing { [weak self] number in
                self?.goToSlide(number - 1, fromApp: true)
            }
        } else {
            slidesBridge.stopFollowing()
        }
    }

    private var voiceConfigKey: String { "\(prefs.modeRaw)|\(prefs.speechLocaleID)|\(prefs.onDeviceOnly)" }
    private var captionConfigKey: String { "\(prefs.captionsEnabled)|\(prefs.captionLocaleID)" }

    private func startMode() {
        appliedVoiceConfig = voiceConfigKey
        voice.stop()
        guard isVisible, !isPaused else { return }
        if prefs.mode == .voice {
            voice.setNoiseGate(enabled: prefs.noiseGateEnabled, dB: prefs.noiseGateDB)
            let ctx = contextualWords()
            Task { await voice.start(locale: Locale(identifier: prefs.speechLocaleID), onDeviceOnly: prefs.onDeviceOnly, contextualStrings: ctx) }
        }
    }

    /// Rare words from the script help the recognizer hear them.
    private func contextualWords() -> [String] {
        guard let s = script else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        let ns = s.fullText as NSString
        for t in TextTokenizer.tokens(in: s.fullText) where t.norm.count >= 6 || ns.substring(with: t.range).first?.isUppercase == true {
            let w = ns.substring(with: t.range)
            if seen.insert(w.lowercased()).inserted { out.append(w) }
            if out.count >= 100 { break }
        }
        return out
    }

    private func handleSpeech(_ u: SpeechStream.Update) {
        guard isVisible, !isPaused, countdown == nil, prefs.mode == .voice else { return }
        if u.newTask { matcher.beginNewTranscript() }
        let before = matcher.position
        if matcher.update(transcript: u.words) {
            let m = Double(matcher.position)
            if matcher.position < before {
                position = m                       // re-read: go back at once
            } else {
                // Keep a forward guess if it is still close; never stay behind the heard place.
                position = max(m, min(position, m + Self.voiceLead))
            }
            currentWord = matcher.position
            noteActivity()
        }
    }

    /// How far, in words, the scroll may run ahead of the last heard word while you speak.
    /// Speech results arrive a little late; this hides most of that delay.
    static let voiceLead = 1.5

    /// Called by the text view every frame. Moves the place in auto-scroll mode,
    /// and in voice mode moves a little ahead at your pace while you are speaking.
    func advance(by dt: Double) {
        guard isVisible, !isPaused, countdown == nil, !tokens.isEmpty else { return }
        if prefs.mode == .voice {
            guard Date().timeIntervalSince(voice.lastSpeechDate) < 0.35 else { return }
            let cap = min(Double(matcher.position) + Self.voiceLead, Double(tokens.count))
            if position < cap { position = min(cap, position + prefs.calibratedWPM / 60 * dt) }
            return
        }
        guard prefs.mode == .auto else { return }
        let maxPos = Double(tokens.count)
        guard position < maxPos else { return }
        position = min(maxPos, position + prefs.autoSpeedWPM / 60 * dt)
        let w = Int(position)
        if w != currentWord { currentWord = w }
    }

    /// Called when the user scrolls the text with the trackpad or mouse.
    func userScrolled(toWord w: Int) {
        let clamped = min(max(w, 0), tokens.count)
        position = Double(clamped)
        currentWord = clamped
        matcher.jump(to: clamped)
        noteActivity()
    }

    func moveLines(_ lines: Int) {
        guard let layout else { return }
        let w = layout.wordIndex(movingLines: lines, from: currentWord)
        userScrolled(toWord: w)
    }

    func restart() {
        setText(text, word: 0)
        if let s = script, s.kind == .presentation, slideIndex != 0 { goToSlide(0) }
        elapsed = 0
        noteActivity()
    }

    func togglePause() {
        guard isVisible else { return }
        isPaused.toggle()
        if isPaused {
            voice.stop()
            flash("Paused")
        } else {
            // Words said during the pause must not move the place.
            matcher.jump(to: currentWord)
            startMode()
        }
        noteActivity()
    }

    func setMode(_ m: ScrollMode) {
        prefs.mode = m
        matcher.jump(to: currentWord)
        if isVisible && countdown == nil { startMode() }
        flash(m.label)
    }

    func cycleMode() {
        let all = ScrollMode.allCases
        let i = all.firstIndex(of: prefs.mode) ?? 0
        setMode(all[(i + 1) % all.count])
    }

    func changeSpeed(by delta: Double) {
        prefs.autoSpeedWPM += delta
        flash("\(Int(prefs.autoSpeedWPM)) words per minute")
        noteActivity()
    }

    func toggleGhost() {
        prefs.ghostMode.toggle()
        flash(prefs.ghostMode ? "Ghost Mode on" : "Ghost Mode off")
    }

    func toggleCaptions() {
        prefs.captionsEnabled.toggle()
        flash(prefs.captionsEnabled ? "Live captions on" : "Live captions off")
    }

    func noteActivity() { lastActivity = Date() }

    func flash(_ message: String) {
        toastWork?.cancel()
        toast = message
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.toast = nil } }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }

    // MARK: Timer, pace and auto-hide

    var targetDuration: TimeInterval? {
        if let t = script?.targetDuration, t > 0 { return t }
        return prefs.defaultTargetMinutes > 0 ? prefs.defaultTargetMinutes * 60 : nil
    }

    /// Share of the whole script (all slides) already read, 0...1.
    var progress: Double {
        guard let s = script else { return 0 }
        if s.kind == .presentation {
            let counts = s.slides.map { TextTokenizer.wordCount($0.notes) }
            let total = counts.reduce(0, +)
            guard total > 0 else { return s.slides.isEmpty ? 0 : Double(slideIndex) / Double(s.slides.count) }
            let before = counts.prefix(slideIndex).reduce(0, +)
            return min(1, Double(before + min(currentWord, counts[safe: slideIndex] ?? 0)) / Double(total))
        }
        return tokens.isEmpty ? 0 : min(1, Double(currentWord) / Double(tokens.count))
    }

    private func startSecondTimer() {
        secondTimer?.invalidate()
        secondTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickSecond() }
        }
    }

    private func tickSecond() {
        guard isVisible else { return }
        if voice.isSpeaking || Date().timeIntervalSince(voice.lastSpeechDate) < 1.5 { noteActivity() }
        if !isPaused && countdown == nil { elapsed += 1 }
        if let target = targetDuration, elapsed > 3 {
            let diff = progress - elapsed / target
            pace = diff > 0.05 ? .ahead : (diff < -0.05 ? .behind : .onPace)
        } else {
            pace = .none
        }
        if prefs.autoHideMinutes > 0, Date().timeIntervalSince(lastActivity) > Double(prefs.autoHideMinutes) * 60 {
            hide()
        }
    }

    // MARK: Panel

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = PrompterPanel()
        let root = AnyView(PrompterRootView(controller: self))
        let h = NSHostingView(rootView: root)
        h.sizingOptions = []
        p.contentView = h
        panel = p
        host = h
    }

    var panelSize: CGSize {
        let g = geometry
        let notchW = g?.notchWidth ?? 180
        let w = max(CGFloat(prefs.panelWidth), notchW + 160)
        return CGSize(width: w, height: (g?.notchHeight ?? 32) + contentHeight + captionsHeight)
    }

    func layoutPanel() {
        guard let screen = NotchGeometry.targetScreen(choice: prefs.displayChoice) else { return }
        let g = NotchGeometry(screen: screen)
        geometry = g
        guard let panel else { return }
        let size = panelSize
        // On a notched display the camera is centered, so no shift is needed.
        let offset = g.hasNotch ? 0 : CGFloat(prefs.horizontalOffset)
        var x = screen.frame.midX - size.width / 2 + offset
        x = min(max(x, screen.frame.minX), screen.frame.maxX - size.width)
        let frame = NSRect(x: x, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }

    private func observePrefs() {
        withObservationTracking {
            _ = prefs.panelWidth; _ = prefs.panelHeight; _ = prefs.displayChoice
            _ = prefs.horizontalOffset; _ = prefs.ghostMode; _ = prefs.captionsEnabled
            _ = prefs.noiseGateEnabled; _ = prefs.noiseGateDB; _ = prefs.modeRaw
            _ = prefs.speechLocaleID; _ = prefs.onDeviceOnly; _ = prefs.captionLocaleID
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.applyPrefs()
                    self.observePrefs()
                }
            }
        }
    }

    @ObservationIgnored private var appliedVoiceConfig = ""
    @ObservationIgnored private var appliedCaptionConfig = ""

    private func applyPrefs() {
        layoutPanel()
        panel?.setGhost(prefs.ghostMode)
        voice.setNoiseGate(enabled: prefs.noiseGateEnabled, dB: prefs.noiseGateDB)
        guard isVisible else { return }
        if voiceConfigKey != appliedVoiceConfig {
            appliedVoiceConfig = voiceConfigKey
            if countdown == nil && !isPaused {
                matcher.jump(to: currentWord)
                startMode()
            }
        }
        if captionConfigKey != appliedCaptionConfig {
            appliedCaptionConfig = captionConfigKey
            if prefs.captionsEnabled { captions.start(localeID: prefs.captionLocaleID) } else { captions.stop() }
        }
    }

    #if DEBUG
    /// Writes a PNG of the panel (for checking the layout during development).
    func debugSnapshot(to path: String) {
        guard let view = panel?.contentView else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    #endif

    /// Drag on the panel's top strip moves it sideways, to line up with an external camera.
    func dragOffset(by dx: CGFloat) {
        guard let g = geometry, !g.hasNotch else { return }
        let limit = Double(g.screen.frame.width / 2)
        prefs.horizontalOffset = min(max(prefs.horizontalOffset + Double(dx), -limit), limit)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
