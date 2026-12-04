import AppKit
import Carbon.HIToolbox

/// A key plus modifiers.
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    /// NSEvent.ModifierFlags raw value (command, option, control, shift only).
    var modifiers: UInt

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    var hasCommandOrControl: Bool { flags.contains(.command) || flags.contains(.control) }

    var display: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + KeyCombo.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_F1: return "F1"; case kVK_F2: return "F2"; case kVK_F3: return "F3"; case kVK_F4: return "F4"
        case kVK_F5: return "F5"; case kVK_F6: return "F6"; case kVK_F7: return "F7"; case kVK_F8: return "F8"
        case kVK_F9: return "F9"; case kVK_F10: return "F10"; case kVK_F11: return "F11"; case kVK_F12: return "F12"
        default: return characterForKeyCode(code)?.uppercased() ?? "#\(code)"
        }
    }

    /// The character a key makes on the current keyboard layout.
    private static func characterForKeyCode(_ code: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &dead, chars.count, &len, &chars)
            guard status == noErr, len > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: len)
        }
    }

    static func from(event: NSEvent) -> KeyCombo {
        let f = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return KeyCombo(keyCode: UInt32(event.keyCode), modifiers: f.rawValue)
    }
}

enum HotKeyAction: String, CaseIterable, Codable, Identifiable {
    case togglePrompter, pauseResume, speedUp, speedDown, scrollBack, scrollForward,
         nextSlide, previousSlide, restart, switchMode, toggleCaptions, toggleGhost

    var id: String { rawValue }

    var label: String {
        switch self {
        case .togglePrompter: return "Show or hide prompter"
        case .pauseResume: return "Pause or resume"
        case .speedUp: return "Faster"
        case .speedDown: return "Slower"
        case .scrollBack: return "Back one line"
        case .scrollForward: return "Forward one line"
        case .nextSlide: return "Next slide"
        case .previousSlide: return "Previous slide"
        case .restart: return "Start script again"
        case .switchMode: return "Switch scroll mode"
        case .toggleCaptions: return "Live captions on or off"
        case .toggleGhost: return "Ghost Mode on or off"
        }
    }

    /// The show/hide shortcut works in every app. The others work only while the prompter is open,
    /// so they never take a key from the app you type in.
    var isAlwaysOn: Bool { self == .togglePrompter }

    static var defaults: [HotKeyAction: KeyCombo] {
        let cmdShift = NSEvent.ModifierFlags([.command, .shift]).rawValue
        let opt = NSEvent.ModifierFlags.option.rawValue
        let ctrlOpt = NSEvent.ModifierFlags([.control, .option]).rawValue
        return [
            .togglePrompter: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: cmdShift),
            .pauseResume: KeyCombo(keyCode: UInt32(kVK_Space), modifiers: ctrlOpt),
            .speedUp: KeyCombo(keyCode: UInt32(kVK_UpArrow), modifiers: opt),
            .speedDown: KeyCombo(keyCode: UInt32(kVK_DownArrow), modifiers: opt),
            .scrollBack: KeyCombo(keyCode: UInt32(kVK_UpArrow), modifiers: ctrlOpt),
            .scrollForward: KeyCombo(keyCode: UInt32(kVK_DownArrow), modifiers: ctrlOpt),
            .nextSlide: KeyCombo(keyCode: UInt32(kVK_RightArrow), modifiers: ctrlOpt),
            .previousSlide: KeyCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: ctrlOpt),
            .restart: KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: ctrlOpt),
            .switchMode: KeyCombo(keyCode: UInt32(kVK_ANSI_M), modifiers: ctrlOpt),
            .toggleCaptions: KeyCombo(keyCode: UInt32(kVK_ANSI_C), modifiers: ctrlOpt),
            .toggleGhost: KeyCombo(keyCode: UInt32(kVK_ANSI_G), modifiers: ctrlOpt),
        ]
    }
}

/// Registers system-wide shortcuts with Carbon. This needs no Accessibility permission.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    var handler: ((HotKeyAction) -> Void)?
    private(set) var bindings: [HotKeyAction: KeyCombo] = HotKeyAction.defaults
    private var refs: [HotKeyAction: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var readingKeysActive = false
    /// Paused while the user records a new shortcut, so the old one does not fire.
    var suspended = false { didSet { apply() } }

    nonisolated static let signature: OSType = 0x4C4E534C // "LNSL"

    private init() {
        load()
        installHandler()
    }

    func load() {
        let data = Prefs.shared.hotKeyData
        if !data.isEmpty, let saved = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            var b = HotKeyAction.defaults
            for (k, v) in saved { if let a = HotKeyAction(rawValue: k) { b[a] = v } }
            bindings = b
        }
    }

    func set(_ combo: KeyCombo?, for action: HotKeyAction) {
        bindings[action] = combo
        if combo == nil { bindings.removeValue(forKey: action) }
        save()
        apply()
    }

    func resetToDefaults() {
        bindings = HotKeyAction.defaults
        save()
        apply()
    }

    /// Returns the action that already uses this combo, if any.
    func conflict(for combo: KeyCombo, except action: HotKeyAction) -> HotKeyAction? {
        bindings.first { $0.key != action && $0.value == combo }?.key
    }

    private func save() {
        let dict = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        Prefs.shared.hotKeyData = (try? JSONEncoder().encode(dict)) ?? Data()
    }

    /// Turns the reading shortcuts on or off (on while the prompter is open).
    func setReadingKeysActive(_ active: Bool) {
        guard active != readingKeysActive else { return }
        readingKeysActive = active
        apply()
    }

    func apply() {
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs = [:]
        guard !suspended else { return }
        for (i, action) in HotKeyAction.allCases.enumerated() {
            guard let combo = bindings[action] else { continue }
            if !action.isAlwaysOn && !readingKeysActive { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(i + 1))
            let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetEventDispatcherTarget(), 0, &ref)
            if status == noErr, let ref { refs[action] = ref }
            else { NSLog("Lensline: could not register shortcut \(combo.display) for \(action.rawValue) (\(status))") }
        }
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard err == noErr, hkID.signature == HotKeyCenter.signature else { return OSStatus(eventNotHandledErr) }
            let index = Int(hkID.id) - 1
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard HotKeyAction.allCases.indices.contains(index) else { return }
                    HotKeyCenter.shared.handler?(HotKeyAction.allCases[index])
                }
            }
            return noErr
        }, 1, &spec, nil, &eventHandler)
    }
}
