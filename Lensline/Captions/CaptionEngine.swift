import AVFoundation
import Observation
import ScreenCaptureKit

/// Live captions: writes what other people on the call say.
/// Takes the Mac's sound output (not the microphone) with ScreenCaptureKit and turns it into text on this Mac.
@MainActor
@Observable
final class CaptionEngine {
    private(set) var displayText = ""
    private(set) var status: String?
    private(set) var isRunning = false

    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var speech: SpeechStream?
    @ObservationIgnored private let output = CaptureOutput()
    @ObservationIgnored private var committed = ""
    @ObservationIgnored private var current = ""
    @ObservationIgnored private var maintenance: Timer?
    @ObservationIgnored private var lastText = Date()
    @ObservationIgnored private var startToken = 0

    static let maxCharacters = 220

    func start(localeID: String) {
        stop()
        startToken += 1
        let token = startToken
        status = "Starting captions…"
        Task { await self.startAsync(localeID: localeID, token: token) }
    }

    private func startAsync(localeID: String, token: Int) async {
        guard await SpeechStream.requestSpeechAccess() else {
            status = "Allow Speech Recognition for Lensline in System Settings to see captions."
            return
        }
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            status = "Allow Screen & System Audio Recording for Lensline in System Settings, then turn captions on again."
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard token == startToken else { return }
            guard let display = content.displays.first else { status = "No display found."; return }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 1
            // Video is not used. Keep it as small and slow as possible.
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.queueDepth = 3

            let speech = SpeechStream(locale: Locale(identifier: localeID), onDeviceOnly: Prefs.shared.onDeviceOnly)
            speech.onUpdate = { [weak self] u in self?.handle(u) }
            speech.onError = { [weak self] msg in self?.status = msg }
            output.onAudio = { [weak speech] sample in speech?.append(sample) }

            let s = SCStream(filter: filter, configuration: config, delegate: nil)
            try s.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            try s.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            speech.start()
            try await s.startCapture()
            guard token == startToken else {
                try? await s.stopCapture()
                speech.stop()
                return
            }
            self.stream = s
            self.speech = speech
            isRunning = true
            status = nil
            maintenance = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let quiet = Date().timeIntervalSince(self.lastText) > 1.2
                    self.speech?.maintain(isQuiet: quiet)
                    // Clear old captions after a long silence.
                    if Date().timeIntervalSince(self.lastText) > 12, !self.displayText.isEmpty {
                        self.committed = ""; self.current = ""; self.displayText = ""
                    }
                }
            }
        } catch {
            status = "Captions could not start: \(error.localizedDescription)"
        }
    }

    func stop() {
        startToken += 1
        maintenance?.invalidate()
        maintenance = nil
        speech?.stop()
        speech = nil
        if let s = stream { Task { try? await s.stopCapture() } }
        stream = nil
        output.onAudio = nil
        isRunning = false
        committed = ""
        current = ""
        displayText = ""
        status = nil
    }

    private func handle(_ u: SpeechStream.Update) {
        if u.newTask && !current.isEmpty {
            committed = (committed + " " + current).trimmingCharacters(in: .whitespaces)
            current = ""
        }
        if u.text != current { lastText = Date() }
        current = u.text
        let all = (committed + " " + current).trimmingCharacters(in: .whitespaces)
        displayText = String(all.suffix(Self.maxCharacters))
        if committed.count > Self.maxCharacters * 2 { committed = String(committed.suffix(Self.maxCharacters)) }
    }
}

final class CaptureOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "lensline.captions.audio")
    var onAudio: ((CMSampleBuffer) -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        onAudio?(sampleBuffer)
    }
}
