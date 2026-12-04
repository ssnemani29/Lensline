import SwiftUI

/// The notch outline: square top edge with small outward curves at the corners
/// (so it blends into the hardware notch), and rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat = 8
    var bottomRadius: CGFloat = 22

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let tr = min(topRadius, rect.width / 4)
        let br = min(bottomRadius, (rect.height - tr) / 2, (rect.width - 2 * tr) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr, y: rect.minY + tr), control: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr + br, y: rect.maxY), control: CGPoint(x: rect.minX + tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br), control: CGPoint(x: rect.maxX - tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct PrompterRootView: View {
    @Bindable var controller: PrompterController
    @State private var glowPhase = 0.0
    private var prefs: Prefs { controller.prefs }

    var body: some View {
        GeometryReader { geo in
            let g = controller.geometry
            let notchH = g?.notchHeight ?? 32
            let notchW = g?.notchWidth ?? 180
            let fullW = geo.size.width
            let fullH = notchH + controller.contentHeight + controller.captionsHeight
            let w = controller.isExpanded ? fullW : notchW + 16
            let h = controller.isExpanded ? fullH : notchH

            ZStack(alignment: .top) {
                background(width: w, height: h)
                    .frame(width: w, height: h)

                if controller.isExpanded {
                    VStack(spacing: 0) {
                        topBar(notchWidth: notchW, notchHeight: notchH, hasNotch: g?.hasNotch ?? false)
                            .frame(height: notchH)
                        scriptArea
                            .frame(height: controller.contentHeight)
                        if prefs.captionsEnabled {
                            CaptionBand(engine: controller.captions)
                                .frame(height: controller.captionsHeight)
                        }
                    }
                    .frame(width: fullW - 16, height: fullH)
                    .transition(.opacity.animation(.easeOut(duration: 0.25).delay(controller.reduceMotion ? 0 : 0.12)))
                }
            }
            .frame(width: fullW, height: geo.size.height, alignment: .top)
            .contentShape(NotchShape().path(in: CGRect(x: (fullW - w) / 2, y: 0, width: w, height: h)))
            .onHover { controller.isHovering = $0 }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: Background styles

    @ViewBuilder
    private func background(width: CGFloat, height: CGFloat) -> some View {
        let shape = NotchShape()
        switch prefs.style {
        case .classic, .lightBeam:
            shape.fill(Color.black)
        case .colorGlow:
            shape.fill(Color.black)
                .overlay(
                    shape.stroke(
                        AngularGradient(colors: [.pink, .orange, .yellow, .mint, .cyan, .indigo, .pink],
                                        center: .center, angle: .degrees(glowPhase)),
                        lineWidth: 2.5)
                    .blur(radius: 6)
                    .opacity(0.35 + 0.65 * controller.voice.level)
                    .mask(shape.fill(LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .center)))
                )
                .onAppear {
                    withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { glowPhase = 360 }
                }
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.45)), in: shape)
                    .overlay(shape.fill(Color.black.opacity(0.25)))
            } else {
                VisualEffectBlur().clipShape(shape).overlay(shape.fill(Color.black.opacity(0.35)))
            }
        }
    }

    // MARK: Top bar (beside the camera)

    private func topBar(notchWidth: CGFloat, notchHeight: CGFloat, hasNotch: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                if prefs.showVoiceIndicator { voiceIndicator }
                if let title = controller.slideTitle {
                    Text("\(controller.slideIndex + 1)/\(controller.slideCount) · \(title)")
                        .lineLimit(1)
                        .panelHint("Slide \(controller.slideIndex + 1) of \(controller.slideCount): \(title)", controller)
                }
                if prefs.ghostMode {
                    Image(systemName: "eye.slash")
                        .panelHint("Ghost Mode is on: hidden from screen sharing and recordings", controller)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18)

            // The camera sits here.
            Color.clear.frame(width: notchWidth)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                    controller.dragOffset(by: v.translation.width - lastDrag)
                    lastDrag = v.translation.width
                }.onEnded { _ in lastDrag = 0 })

            HStack(spacing: 6) {
                if prefs.showTimer { timerLabel }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 18)
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(.white.opacity(0.75))
    }

    @State private var lastDrag: CGFloat = 0

    private var voiceIndicator: some View {
        HStack(spacing: 4) {
            switch prefs.mode {
            case .voice:
                Waveform(levels: Array(controller.voice.history.suffix(7)), active: controller.voice.isListening && !controller.isPaused)
                    .frame(width: 22, height: 12)
                    .panelHint(controller.isPaused ? "Voice scrolling is paused"
                               : (controller.voice.isListening ? "Voice scrolling: listening to you" : "Voice scrolling: starting the microphone"), controller)
                if let err = controller.voice.errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                        .panelHint(err, controller)
                }
            case .auto:
                HStack(spacing: 3) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                    Text("\(Int(prefs.autoSpeedWPM)) wpm")
                }
                .panelHint("Auto scroll at \(Int(prefs.autoSpeedWPM)) words per minute" + keys(.speedUp, .speedDown), controller)
            case .manual:
                Image(systemName: "hand.draw")
                    .panelHint("Manual scroll: use the trackpad or mouse wheel", controller)
            }
        }
    }

    private var timerLabel: some View {
        HStack(spacing: 5) {
            if controller.pace != .none {
                HStack(spacing: 4) {
                    Circle().fill(paceColor).frame(width: 6, height: 6)
                    Text(controller.pace.label)
                }
                .panelHint(paceHint, controller)
            }
            if let target = controller.targetDuration {
                let remaining = target - controller.elapsed
                Text(remaining >= 0 ? "−" + formatTime(remaining) : "+" + formatTime(-remaining))
                    .foregroundStyle(remaining < 0 ? Color.red : Color.white.opacity(0.75))
                    .panelHint(remaining >= 0 ? "Time left of your \(formatTime(target)) target" : "Over your \(formatTime(target)) target", controller)
            } else {
                Text(formatTime(controller.elapsed))
                    .panelHint("Time since you started. Set a target length in the editor.", controller)
            }
        }
        .monospacedDigit()
    }

    private var paceHint: String {
        switch controller.pace {
        case .ahead: return "Ahead of your target time: you can slow down"
        case .onPace: return "On pace for your target time"
        case .behind: return "Behind your target time: pick up the pace"
        case .none: return ""
        }
    }

    private var paceColor: Color {
        switch controller.pace {
        case .ahead: return .yellow
        case .onPace: return .green
        case .behind: return .orange
        case .none: return .clear
        }
    }

    // MARK: Script area

    private var scriptArea: some View {
        ZStack {
            if controller.tokens.isEmpty {
                Text(controller.script == nil ? "No script" : "This slide has no notes")
                    .foregroundStyle(.white.opacity(0.5))
                    .font(.system(size: 14, weight: .medium))
            } else {
                PrompterTextView(source: controller, text: controller.text, version: controller.textVersion,
                                 config: .from(prefs, mode: prefs.mode),
                                 registerLayout: { controller.layout = $0 })
            }

            if let c = controller.countdown {
                Text("\(c)")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.75))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy, value: c)
            }

            VStack {
                HStack {
                    Spacer()
                    if let hint = controller.hint {
                        Text(hint)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Capsule().fill(Color(white: 0.22)))
                            .foregroundStyle(.white)
                    } else if controller.isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .foregroundStyle(.white)
                            .transition(.scale.combined(with: .opacity))
                    }
                    Spacer()
                }
                Spacer()
                if let toast = controller.toast {
                    Text(toast)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.2)))
                        .foregroundStyle(.white)
                        .transition(.opacity)
                }
                if controller.isHovering && prefs.showControlsOnHover {
                    PrompterControls(controller: controller)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.vertical, 4)
            .animation(.easeOut(duration: 0.18), value: controller.isHovering)
            .animation(.easeOut(duration: 0.18), value: controller.isPaused)
            .animation(.easeOut(duration: 0.18), value: controller.toast)
            .animation(.easeOut(duration: 0.12), value: controller.hint)
        }
    }
}

func formatTime(_ t: TimeInterval) -> String {
    let s = Int(t.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Small buttons that show while the pointer is over the prompter.
struct PrompterControls: View {
    let controller: PrompterController
    private var prefs: Prefs { controller.prefs }

    var body: some View {
        HStack(spacing: 2) {
            if controller.slideCount > 0 {
                btn("chevron.left", "Previous slide" + keys(.previousSlide)) { controller.previousSlide() }
            }
            btn("backward.end.fill", "Start the script again" + keys(.restart)) { controller.restart() }
            btn(controller.isPaused ? "play.fill" : "pause.fill", (controller.isPaused ? "Resume" : "Pause") + keys(.pauseResume)) { controller.togglePause() }
            Menu {
                ForEach(ScrollMode.allCases) { m in
                    Button { controller.setMode(m) } label: {
                        Label(m.label, systemImage: prefs.mode == m ? "checkmark" : m.symbol)
                    }
                }
            } label: {
                Image(systemName: prefs.mode.symbol)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .panelHint("Scroll mode: \(prefs.mode.label). Click to change.", controller)
            if prefs.mode == .auto {
                btn("minus", "Slower" + keys(.speedDown)) { controller.changeSpeed(by: -10) }
                btn("plus", "Faster" + keys(.speedUp)) { controller.changeSpeed(by: 10) }
            }
            btn(prefs.captionsEnabled ? "captions.bubble.fill" : "captions.bubble",
                prefs.captionsEnabled ? "Live captions are on. Click to turn off." : "Live captions: show what people on the call say") { controller.toggleCaptions() }
            btn(prefs.ghostMode ? "eye.slash.fill" : "eye",
                prefs.ghostMode ? "Ghost Mode is on: hidden from screen shares. Click to turn off."
                                : "Ghost Mode is off: click to hide the prompter from screen shares") { controller.toggleGhost() }
            if controller.slideCount > 0 {
                btn("chevron.right", "Next slide" + keys(.nextSlide)) { controller.nextSlide() }
            }
            btn("xmark", "Hide the prompter" + keys(.togglePrompter)) { controller.hide() }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(Color(white: 0.16).opacity(0.95)))
        .foregroundStyle(.white)
    }

    private func btn(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .panelHint(help, controller)
    }
}

/// " (⌃⌥Space)" for the current shortcuts of the actions, or "" if none are set.
@MainActor
func keys(_ actions: HotKeyAction...) -> String {
    let d = actions.compactMap { HotKeyCenter.shared.bindings[$0]?.display }
    return d.isEmpty ? "" : " (" + d.joined(separator: " / ") + ")"
}

extension View {
    /// Shows `text` in the prompter while the pointer is over this view.
    func panelHint(_ text: String, _ controller: PrompterController) -> some View {
        onHover { inside in
            if inside { controller.hint = text } else if controller.hint == text { controller.hint = nil }
        }
        .help(text)
    }
}

struct Waveform: View {
    let levels: [Double]
    let active: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, l in
                Capsule()
                    .fill(active ? Color.green : Color.white.opacity(0.4))
                    .frame(width: 2, height: max(2, 12 * (active ? l : 0.1)))
            }
        }
        .animation(.linear(duration: 0.08), value: levels)
    }
}

struct VisualEffectBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Live captions under the script.
struct CaptionBand: View {
    let engine: CaptionEngine

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "captions.bubble.fill").foregroundStyle(.white.opacity(0.5))
            Text(engine.displayText.isEmpty ? (engine.status ?? "Listening to the call…") : engine.displayText)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.white.opacity(engine.displayText.isEmpty ? 0.5 : 0.92))
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 18)
        .background(Color.white.opacity(0.06))
    }
}
