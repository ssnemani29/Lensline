import AppKit
import AVFoundation
import Observation

/// Listens to the microphone and turns speech into words on this Mac.
/// Publishes the input level (for the voice indicator) and applies the noise gate.
@MainActor
@Observable
final class VoiceInput {
    /// Input level, 0...1, for meters.
    private(set) var level: Double = 0
    /// Recent levels for the waveform, oldest first.
    private(set) var history: [Double] = Array(repeating: 0, count: 24)
    private(set) var isListening = false
    /// True while the level is above the noise gate.
    private(set) var isSpeaking = false
    private(set) var lastSpeechDate = Date.distantPast
    private(set) var errorMessage: String?

    var onUpdate: ((SpeechStream.Update) -> Void)?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var stream: SpeechStream?
    @ObservationIgnored private var maintenanceTimer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var config: (Locale, Bool, [String])?
    @ObservationIgnored private let gate = GateState()

    /// Shared between the audio thread and the main thread.
    final class GateState: @unchecked Sendable {
        private let lock = NSLock()
        private var _enabled = true
        private var _threshold: Float = -55
        private var _lastLevelPost = Date.distantPast
        var enabled: Bool { get { lock.withLock { _enabled } } set { lock.withLock { _enabled = newValue } } }
        var threshold: Float { get { lock.withLock { _threshold } } set { lock.withLock { _threshold = newValue } } }
        func shouldPostLevel() -> Bool {
            lock.withLock {
                let now = Date()
                if now.timeIntervalSince(_lastLevelPost) > 0.045 { _lastLevelPost = now; return true }
                return false
            }
        }
    }

    func setNoiseGate(enabled: Bool, dB: Double) {
        gate.enabled = enabled
        gate.threshold = Float(dB)
    }

    func start(locale: Locale, onDeviceOnly: Bool, contextualStrings: [String]) async {
        stop()
        errorMessage = nil
        config = (locale, onDeviceOnly, contextualStrings)
        guard await SpeechStream.requestMicrophoneAccess() else {
            errorMessage = "Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone."
            return
        }
        guard await SpeechStream.requestSpeechAccess() else {
            errorMessage = "Speech recognition access is off. Turn it on in System Settings › Privacy & Security › Speech Recognition."
            return
        }
        let stream = SpeechStream(locale: locale, onDeviceOnly: onDeviceOnly, contextualStrings: contextualStrings)
        stream.onUpdate = { [weak self] u in self?.onUpdate?(u) }
        stream.onError = { [weak self] msg in self?.errorMessage = msg }
        self.stream = stream
        if !stream.isAvailable {
            errorMessage = "Speech recognition is not available for \(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier) right now."
        }
        stream.start()
        startEngine()
        isListening = true

        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let s = self.stream else { return }
                s.maintain(isQuiet: Date().timeIntervalSince(self.lastSpeechDate) > 0.6)
            }
        }
        observe()
    }

    func stop() {
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        stream?.stop()
        stream = nil
        isListening = false
        isSpeaking = false
        level = 0
        history = Array(repeating: 0, count: history.count)
    }

    private func startEngine() {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorMessage = "No microphone found."
            return
        }
        let stream = self.stream
        let gate = self.gate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let db = VoiceInput.levelDB(buffer)
            let open = !gate.enabled || db >= gate.threshold
            if !open { VoiceInput.silence(buffer) }
            stream?.append(buffer)
            if gate.shouldPostLevel() {
                DispatchQueue.main.async { self?.post(db: db, open: open) }
            }
        }
        engine.prepare()
        do {
            try engine.start()
            self.engine = engine
        } catch {
            input.removeTap(onBus: 0)
            errorMessage = "Could not start the microphone: \(error.localizedDescription)"
        }
    }

    private func restartEngine() {
        guard isListening else { return }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        stream?.restart()
        startEngine()
    }

    private func observe() {
        // Input device changed (AirPods connected, mic unplugged).
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let e = note.object as? AVAudioEngine, e === self.engine else { return }
                self.restartEngine()
            }
        })
        // After sleep, the audio engine must start again.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.restartEngine() }
            }
        })
    }

    private func post(db: Float, open: Bool) {
        // Map -70...-10 dB to 0...1.
        let norm = Double(min(max((db + 70) / 60, 0), 1))
        level = level * 0.4 + norm * 0.6
        history.removeFirst()
        history.append(open ? level : level * 0.3)
        isSpeaking = open && db > -60
        if isSpeaking { lastSpeechDate = Date() }
    }

    nonisolated static func levelDB(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let ch = buffer.floatChannelData?[0] else { return -100 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let rms = (sum / Float(n)).squareRoot()
        return rms > 0 ? 20 * log10(rms) : -100
    }

    nonisolated static func silence(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        for c in 0..<Int(buffer.format.channelCount) {
            memset(data[c], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        }
    }
}
