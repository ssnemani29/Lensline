import AppKit
import Observation
import SwiftUI

enum ScrollMode: String, CaseIterable, Identifiable, Codable {
    case voice, auto, manual
    var id: String { rawValue }
    var label: String {
        switch self {
        case .voice: return "Voice"
        case .auto: return "Auto scroll"
        case .manual: return "Manual"
        }
    }
    var symbol: String {
        switch self {
        case .voice: return "waveform"
        case .auto: return "play.circle"
        case .manual: return "hand.draw"
        }
    }
}

enum PrompterStyle: String, CaseIterable, Identifiable {
    case classic, colorGlow, liquidGlass, lightBeam
    var id: String { rawValue }
    var label: String {
        switch self {
        case .classic: return "Classic"
        case .colorGlow: return "Color Glow"
        case .liquidGlass: return "Liquid Glass"
        case .lightBeam: return "Light Beam"
        }
    }
}

enum TextAlignmentPref: String, CaseIterable, Identifiable {
    case leading, center
    var id: String { rawValue }
}

/// Settings, saved in UserDefaults. Every property writes itself when it changes.
@MainActor
@Observable
final class Prefs {
    static let shared = Prefs()
    @ObservationIgnored private let d = UserDefaults.standard

    static let fontChoices = ["SF Mono", "SF Pro", "SF Pro Rounded", "New York", "Helvetica Neue",
                              "Avenir Next", "Menlo", "Georgia", "Verdana"]

    // MARK: Prompter look
    var fontName: String { didSet { d.set(fontName, forKey: "fontName") } }
    var fontSize: Double { didSet { d.set(fontSize, forKey: "fontSize") } }
    var lineSpacing: Double { didSet { d.set(lineSpacing, forKey: "lineSpacing") } }
    var panelWidth: Double { didSet { d.set(panelWidth, forKey: "panelWidth") } }
    var panelHeight: Double { didSet { d.set(panelHeight, forKey: "panelHeight") } }
    var styleRaw: String { didSet { d.set(styleRaw, forKey: "style") } }
    var textColorHex: String { didSet { d.set(textColorHex, forKey: "textColor") } }
    var highlightColorHex: String { didSet { d.set(highlightColorHex, forKey: "highlightColor") } }
    var dimReadText: Bool { didSet { d.set(dimReadText, forKey: "dimReadText") } }
    var mirror: Bool { didSet { d.set(mirror, forKey: "mirror") } }
    var rightToLeft: Bool { didSet { d.set(rightToLeft, forKey: "rightToLeft") } }
    var alignmentRaw: String { didSet { d.set(alignmentRaw, forKey: "alignment") } }
    var readingLine: Double { didSet { d.set(readingLine, forKey: "readingLine") } }
    var showTimer: Bool { didSet { d.set(showTimer, forKey: "showTimer") } }
    var showVoiceIndicator: Bool { didSet { d.set(showVoiceIndicator, forKey: "showVoiceIndicator") } }
    var showControlsOnHover: Bool { didSet { d.set(showControlsOnHover, forKey: "showControlsOnHover") } }

    // MARK: Placement
    /// "auto" (the display with a notch, else the main display) or a display's CGDirectDisplayID.
    var displayChoice: String { didSet { d.set(displayChoice, forKey: "displayChoice") } }
    /// Horizontal shift, in points, so the panel lines up with a camera that is not centered.
    var horizontalOffset: Double { didSet { d.set(horizontalOffset, forKey: "horizontalOffset") } }

    // MARK: Scrolling
    var modeRaw: String { didSet { d.set(modeRaw, forKey: "scrollMode") } }
    /// Auto-scroll speed in words per minute, kept for each speech language.
    var speedByLanguage: [String: Double] { didSet { d.set(speedByLanguage, forKey: "speedByLanguage") } }
    /// 0 = smooth and gradual, 1 = tight and reactive.
    var responsiveness: Double { didSet { d.set(responsiveness, forKey: "responsiveness") } }
    var noiseGateEnabled: Bool { didSet { d.set(noiseGateEnabled, forKey: "noiseGateEnabled") } }
    /// Sound below this level (dBFS) does not reach the speech engine.
    var noiseGateDB: Double { didSet { d.set(noiseGateDB, forKey: "noiseGateDB") } }
    var speechLocaleID: String { didSet { d.set(speechLocaleID, forKey: "speechLocale") } }
    var onDeviceOnly: Bool { didSet { d.set(onDeviceOnly, forKey: "onDeviceOnly") } }
    var calibratedWPM: Double { didSet { d.set(calibratedWPM, forKey: "calibratedWPM") } }

    // MARK: Session
    var ghostMode: Bool { didSet { d.set(ghostMode, forKey: "ghostMode") } }
    var startDelay: Int { didSet { d.set(startDelay, forKey: "startDelay") } }
    /// Minutes without activity before the prompter hides. 0 = never.
    var autoHideMinutes: Int { didSet { d.set(autoHideMinutes, forKey: "autoHideMinutes") } }
    var cameraAutoStart: Bool { didSet { d.set(cameraAutoStart, forKey: "cameraAutoStart") } }
    var cameraAutoHide: Bool { didSet { d.set(cameraAutoHide, forKey: "cameraAutoHide") } }
    var defaultTargetMinutes: Double { didSet { d.set(defaultTargetMinutes, forKey: "defaultTargetMinutes") } }

    // MARK: Presentations & captions
    var followPresentationApp: Bool { didSet { d.set(followPresentationApp, forKey: "followPresentationApp") } }
    var controlPresentationApp: Bool { didSet { d.set(controlPresentationApp, forKey: "controlPresentationApp") } }
    var captionsEnabled: Bool { didSet { d.set(captionsEnabled, forKey: "captionsEnabled") } }
    var captionLocaleID: String { didSet { d.set(captionLocaleID, forKey: "captionLocale") } }

    // MARK: App
    var hasOnboarded: Bool { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    var currentScriptID: String { didSet { d.set(currentScriptID, forKey: "currentScriptID") } }
    var hotKeyData: Data { didSet { d.set(hotKeyData, forKey: "hotKeys") } }

    private init() {
        let d = UserDefaults.standard
        func v<T>(_ key: String, _ def: T) -> T { (d.object(forKey: key) as? T) ?? def }
        fontName = v("fontName", "SF Mono")
        fontSize = v("fontSize", 24.0)
        lineSpacing = v("lineSpacing", 1.2)
        panelWidth = v("panelWidth", 560.0)
        panelHeight = v("panelHeight", 150.0)
        styleRaw = v("style", PrompterStyle.colorGlow.rawValue)
        textColorHex = v("textColor", "#FFFFFF")
        highlightColorHex = v("highlightColor", "#FFD60A")
        dimReadText = v("dimReadText", true)
        mirror = v("mirror", false)
        rightToLeft = v("rightToLeft", false)
        alignmentRaw = v("alignment", TextAlignmentPref.leading.rawValue)
        readingLine = v("readingLine", 0.45)
        showTimer = v("showTimer", true)
        showVoiceIndicator = v("showVoiceIndicator", true)
        showControlsOnHover = v("showControlsOnHover", true)
        displayChoice = v("displayChoice", "auto")
        horizontalOffset = v("horizontalOffset", 0.0)
        modeRaw = v("scrollMode", ScrollMode.voice.rawValue)
        speedByLanguage = v("speedByLanguage", [String: Double]())
        responsiveness = v("responsiveness", 0.65)
        noiseGateEnabled = v("noiseGateEnabled", true)
        noiseGateDB = v("noiseGateDB", -55.0)
        speechLocaleID = v("speechLocale", Locale.current.identifier)
        onDeviceOnly = v("onDeviceOnly", true)
        calibratedWPM = v("calibratedWPM", 140.0)
        ghostMode = v("ghostMode", false)
        startDelay = v("startDelay", 0)
        autoHideMinutes = v("autoHideMinutes", 0)
        cameraAutoStart = v("cameraAutoStart", false)
        cameraAutoHide = v("cameraAutoHide", false)
        defaultTargetMinutes = v("defaultTargetMinutes", 0.0)
        followPresentationApp = v("followPresentationApp", true)
        controlPresentationApp = v("controlPresentationApp", true)
        captionsEnabled = v("captionsEnabled", false)
        captionLocaleID = v("captionLocale", Locale.current.identifier)
        hasOnboarded = v("hasOnboarded", false)
        currentScriptID = v("currentScriptID", "")
        hotKeyData = v("hotKeys", Data())
    }

    // MARK: Typed accessors

    var style: PrompterStyle {
        get { PrompterStyle(rawValue: styleRaw) ?? .colorGlow }
        set { styleRaw = newValue.rawValue }
    }
    var mode: ScrollMode {
        get { ScrollMode(rawValue: modeRaw) ?? .voice }
        set { modeRaw = newValue.rawValue }
    }
    var alignment: TextAlignmentPref {
        get { TextAlignmentPref(rawValue: alignmentRaw) ?? .leading }
        set { alignmentRaw = newValue.rawValue }
    }
    var textColor: NSColor { NSColor(hex: textColorHex) ?? .white }
    var highlightColor: NSColor { NSColor(hex: highlightColorHex) ?? .systemYellow }

    /// Words per minute for auto scroll in the current speech language.
    var autoSpeedWPM: Double {
        get { speedByLanguage[speechLocaleID] ?? calibratedWPM }
        set { speedByLanguage[speechLocaleID] = min(max(newValue, 40), 400) }
    }

    func font(size: Double? = nil) -> NSFont {
        let s = CGFloat(size ?? fontSize)
        switch fontName {
        case "SF Mono": return .monospacedSystemFont(ofSize: s, weight: .medium)
        case "SF Pro": return .systemFont(ofSize: s, weight: .medium)
        case "SF Pro Rounded":
            let base = NSFont.systemFont(ofSize: s, weight: .medium)
            if let desc = base.fontDescriptor.withDesign(.rounded) { return NSFont(descriptor: desc, size: s) ?? base }
            return base
        case "New York":
            let base = NSFont.systemFont(ofSize: s, weight: .regular)
            if let desc = base.fontDescriptor.withDesign(.serif) { return NSFont(descriptor: desc, size: s) ?? base }
            return base
        default: return NSFont(name: fontName, size: s) ?? .systemFont(ofSize: s, weight: .medium)
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((v >> 24) & 0xFF) / 255; g = CGFloat((v >> 16) & 0xFF) / 255
            b = CGFloat((v >> 8) & 0xFF) / 255; a = CGFloat(v & 0xFF) / 255
        } else {
            r = CGFloat((v >> 16) & 0xFF) / 255; g = CGFloat((v >> 8) & 0xFF) / 255
            b = CGFloat(v & 0xFF) / 255; a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}

extension Binding where Value == Color {
    /// Two-way binding between a SwiftUI color picker and a hex string setting.
    static func hex(_ get: @escaping () -> String, _ set: @escaping (String) -> Void) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(hex: get()) ?? .white) },
                set: { set(NSColor($0).hexString) })
    }
}
