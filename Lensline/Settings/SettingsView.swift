import AppKit
import Carbon.HIToolbox
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            PrompterSettings().tabItem { Label("Prompter", systemImage: "text.alignleft") }
            VoiceSettings().tabItem { Label("Voice", systemImage: "waveform") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            PresentSettings().tabItem { Label("Present", systemImage: "rectangle.on.rectangle") }
        }
        .frame(width: 560)
        .frame(minHeight: 460)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var launchAtLogin = false

    var body: some View {
        @Bindable var p = model.prefs
        Form {
            Section {
                Toggle("Open Lensline when I log in", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, v in model.launchAtLogin = v }
            }
            Section("Ghost Mode") {
                Toggle("Hide the prompter from screen sharing and recordings", isOn: $p.ghostMode)
                Text("You still see it. Zoom, Meet, Teams, QuickTime, OBS and screenshots do not, because macOS leaves the window out of captures. A few apps and macOS versions ignore this request, so check your share preview before you present.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Session") {
                Picker("Countdown before scrolling", selection: $p.startDelay) {
                    Text("None").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Hide after no activity for", selection: $p.autoHideMinutes) {
                    Text("Never").tag(0)
                    ForEach([1, 2, 5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                }
                HStack {
                    Text("Default talk length")
                    Spacer()
                    TextField("", value: $p.defaultTargetMinutes, format: .number).frame(width: 50).textFieldStyle(.roundedBorder)
                    Text("min (0 = no target)").foregroundStyle(.secondary)
                }
            }
            Section("Camera") {
                Toggle("Open the prompter when a camera turns on", isOn: $p.cameraAutoStart)
                Toggle("Hide the prompter when the camera turns off", isOn: $p.cameraAutoHide)
                Text("Works with Zoom, Meet, Teams, FaceTime and any app that uses a camera.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Show Welcome Guide…") { openWindow(id: "onboarding") }
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = model.launchAtLogin }
    }
}

private struct PrompterSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var p = model.prefs
        Form {
            Section("Look") {
                Picker("Style", selection: Binding(get: { p.style }, set: { p.style = $0 })) {
                    ForEach(PrompterStyle.allCases) { Text($0.label).tag($0) }
                }
                Picker("Font", selection: $p.fontName) {
                    ForEach(Prefs.fontChoices, id: \.self) { Text($0).tag($0) }
                }
                LabeledSlider(title: "Text size", value: $p.fontSize, range: 6...72, step: 1, unit: "pt")
                LabeledSlider(title: "Line spacing", value: $p.lineSpacing, range: 0.9...2.0, step: 0.05, unit: "×")
                ColorPicker("Text color", selection: .hex({ p.textColorHex }, { p.textColorHex = $0 }), supportsOpacity: false)
                ColorPicker("Next-word color", selection: .hex({ p.highlightColorHex }, { p.highlightColorHex = $0 }), supportsOpacity: false)
                Toggle("Dim words already read", isOn: $p.dimReadText)
                Picker("Alignment", selection: Binding(get: { p.alignment }, set: { p.alignment = $0 })) {
                    Text("Start").tag(TextAlignmentPref.leading); Text("Center").tag(TextAlignmentPref.center)
                }
                Toggle("Right-to-left text (Arabic, Hebrew, Urdu)", isOn: $p.rightToLeft)
                Toggle("Mirror text (for a beam-splitter teleprompter)", isOn: $p.mirror)
            }
            Section("Size and place") {
                LabeledSlider(title: "Width", value: $p.panelWidth, range: 360...1000, step: 10, unit: "pt")
                LabeledSlider(title: "Height", value: $p.panelHeight, range: 60...420, step: 5, unit: "pt")
                LabeledSlider(title: "Reading line", value: $p.readingLine, range: 0.2...0.8, step: 0.05, unit: "", format: { "\(Int($0 * 100))% down" })
                Picker("Display", selection: $p.displayChoice) {
                    Text("Automatic (notch, then main display)").tag("auto")
                    ForEach(NSScreen.screens, id: \.self) { s in
                        if let id = NotchGeometry.displayID(of: s) { Text(s.localizedName).tag(String(id)) }
                    }
                }
                if !(model.prompter.geometry?.hasNotch ?? true) || p.displayChoice != "auto" {
                    LabeledSlider(title: "Move sideways", value: $p.horizontalOffset, range: -800...800, step: 5, unit: "pt")
                    Text("Line the prompter up with your camera. You can also drag the top strip of the prompter.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Show") {
                Toggle("Timer and pace", isOn: $p.showTimer)
                Toggle("Voice indicator", isOn: $p.showVoiceIndicator)
                Toggle("Controls when the pointer is over the prompter", isOn: $p.showControlsOnHover)
            }
            Section {
                Button("Show Prompter to Preview") { model.prompter.isVisible ? model.prompter.hide() : model.startPrompter() }
            }
        }
        .formStyle(.grouped)
    }
}

private struct VoiceSettings: View {
    @Environment(AppModel.self) private var model
    @State private var meter = VoiceInput()
    @State private var testing = false

    var body: some View {
        @Bindable var p = model.prefs
        Form {
            Section("Scrolling") {
                Picker("Mode", selection: Binding(get: { p.mode }, set: { model.prompter.setMode($0) })) {
                    ForEach(ScrollMode.allCases) { Text($0.label).tag($0) }
                }
                Text(modeHelp(p.mode)).font(.caption).foregroundStyle(.secondary)
                LabeledSlider(title: "Auto-scroll speed", value: Binding(get: { p.autoSpeedWPM }, set: { p.autoSpeedWPM = $0 }),
                              range: 40...400, step: 5, unit: "wpm")
                LabeledSlider(title: "Responsiveness", value: $p.responsiveness, range: 0...1, step: 0.05, unit: "",
                              format: { $0 < 0.34 ? "Smooth" : ($0 < 0.67 ? "Balanced" : "Tight") })
            }
            Section("Speech") {
                Picker("Language", selection: $p.speechLocaleID) {
                    ForEach(SpeechStream.supportedLocales(), id: \.identifier) { l in
                        Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                    }
                    if !SpeechStream.supportedLocales().contains(where: { $0.identifier == p.speechLocaleID }) {
                        Text(p.speechLocaleID).tag(p.speechLocaleID)
                    }
                }
                Toggle("Keep speech on this Mac only", isOn: $p.onDeviceOnly)
                Text("When on, speech is never sent anywhere. Languages without on-device support then cannot follow your voice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Noise gate") {
                Toggle("Ignore background noise", isOn: $p.noiseGateEnabled)
                LabeledSlider(title: "Threshold", value: $p.noiseGateDB, range: -75...(-25), step: 1, unit: "dB")
                    .disabled(!p.noiseGateEnabled)
                HStack {
                    Button(testing ? "Stop Test" : "Test Microphone") {
                        testing.toggle()
                        if testing {
                            meter.setNoiseGate(enabled: p.noiseGateEnabled, dB: p.noiseGateDB)
                            Task { await meter.start(locale: Locale(identifier: p.speechLocaleID), onDeviceOnly: true, contextualStrings: []) }
                        } else { meter.stop() }
                    }
                    ProgressView(value: meter.level).tint(meter.isSpeaking ? .green : .gray)
                }
                Text("Talk normally: the bar should turn green. Stay quiet: it should stay gray.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Your pace") {
                LabeledSlider(title: "Speaking pace", value: $p.calibratedWPM, range: 80...240, step: 5, unit: "wpm")
                Text("Used for read-time estimates, the pace coach and the default auto-scroll speed. Measure it in the Welcome Guide.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: p.noiseGateDB) { _, v in meter.setNoiseGate(enabled: p.noiseGateEnabled, dB: v) }
        .onChange(of: p.noiseGateEnabled) { _, v in meter.setNoiseGate(enabled: v, dB: p.noiseGateDB) }
        .onDisappear { meter.stop(); testing = false }
    }

    private func modeHelp(_ m: ScrollMode) -> String {
        switch m {
        case .voice: return "Follows your voice word by word. Skip a sentence and it finds you. Stop, and it waits."
        case .auto: return "Scrolls at a fixed speed. Change it while reading with ⌥↑ and ⌥↓."
        case .manual: return "Scroll with the trackpad, the mouse, or the line shortcuts."
        }
    }
}

private struct ShortcutSettings: View {
    @State private var refresh = 0

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { a in
                    HStack {
                        Text(a.label)
                        Spacer()
                        HotKeyRecorder(action: a) { refresh += 1 }
                    }
                }
            } footer: {
                Text("“Show or hide prompter” works in every app and needs ⌘ or ⌃. The others work only while the prompter is open, so they never take a key from the app you type in.")
            }
            Section {
                Button("Restore Defaults") { HotKeyCenter.shared.resetToDefaults(); refresh += 1 }
            }
        }
        .formStyle(.grouped)
        .id(refresh)
    }
}

/// Click, then press the new shortcut. Esc cancels; Delete removes the shortcut.
struct HotKeyRecorder: View {
    let action: HotKeyAction
    let changed: () -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Type shortcut…" : (HotKeyCenter.shared.bindings[action]?.display ?? "None"))
                    .frame(minWidth: 110)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            if let message { Text(message).font(.caption2).foregroundStyle(.red) }
        }
        .onDisappear { stop() }
    }

    private func start() {
        message = nil
        recording = true
        HotKeyCenter.shared.suspended = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            handle(e)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyCenter.shared.suspended = false }
        recording = false
    }

    private func handle(_ e: NSEvent) {
        let code = Int(e.keyCode)
        if code == kVK_Escape { stop(); return }
        if code == kVK_Delete || code == kVK_ForwardDelete {
            HotKeyCenter.shared.set(nil, for: action)
            stop(); changed(); return
        }
        let combo = KeyCombo.from(event: e)
        let isFKey = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12].contains(code)
        if action.isAlwaysOn && !combo.hasCommandOrControl {
            message = "Use ⌘ or ⌃ with this shortcut."
            return
        }
        if combo.flags.isEmpty && !isFKey {
            message = "Add a modifier key (⌘ ⌥ ⌃ ⇧)."
            return
        }
        if let other = HotKeyCenter.shared.conflict(for: combo, except: action) {
            message = "Already used for “\(other.label)”."
            return
        }
        HotKeyCenter.shared.set(combo, for: action)
        stop()
        changed()
    }
}

private struct PresentSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var p = model.prefs
        Form {
            Section("Slide notes") {
                Toggle("Follow the slideshow in Keynote or PowerPoint", isOn: $p.followPresentationApp)
                Toggle("Change slides in Keynote or PowerPoint from the prompter", isOn: $p.controlPresentationApp)
                Text("Your notes follow your slides. The first time, macOS asks to let Lensline control Keynote or PowerPoint. For Google Slides, paste speaker notes into a slide-notes script and change slides with the shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Live captions") {
                Toggle("Show live captions under the script", isOn: $p.captionsEnabled)
                Picker("Caption language", selection: $p.captionLocaleID) {
                    ForEach(SpeechStream.supportedLocales(), id: \.identifier) { l in
                        Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                    }
                    if !SpeechStream.supportedLocales().contains(where: { $0.identifier == p.captionLocaleID }) {
                        Text(p.captionLocaleID).tag(p.captionLocaleID)
                    }
                }
                Text("Captions write what people on the call say, from your Mac's sound output. macOS asks for Screen & System Audio Recording permission. Speech is turned into text on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                if let status = model.captions.status { Text(status).font(.caption).foregroundStyle(.orange) }
            }
            Section("Siri and Shortcuts") {
                Text("Say “Start Lensline”, or use the Lensline actions in the Shortcuts app: start, stop, pause, resume, next slide, previous slide. Links like lensline://start also work.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    var format: ((Double) -> String)?

    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: range, step: step)
            Text(format?(value) ?? (step < 1 ? String(format: "%.2f", value) : "\(Int(value))") + (unit.isEmpty || format != nil ? "" : " \(unit)"))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
    }
}
