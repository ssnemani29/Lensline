import AVFoundation
import Speech

/// Wraps SFSpeechRecognizer for a long, live audio stream.
/// One recognition task cannot run forever, so this class starts a new task when a task ends,
/// after an error, or when a task gets old. Results from old tasks are dropped.
final class SpeechStream: @unchecked Sendable {
    struct Update {
        /// Normalized words of the current task's transcript.
        var words: [String]
        /// The transcript as text, for captions.
        var text: String
        /// True for the first update of a new task.
        var newTask: Bool
    }

    /// Called on the main thread.
    var onUpdate: ((Update) -> Void)?
    var onError: ((String) -> Void)?

    private let recognizer: SFSpeechRecognizer?
    private let onDeviceOnly: Bool
    private let contextualStrings: [String]
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var taskStart = Date()
    private var running = false
    private var recentErrors: [Date] = []
    private var pendingNewTask = false
    private var lastAudioAboveFloor = Date()

    /// Tasks older than this restart at the next quiet moment.
    static let softTaskLimit: TimeInterval = 40
    /// Tasks older than this restart at once.
    static let hardTaskLimit: TimeInterval = 55

    init(locale: Locale, onDeviceOnly: Bool, contextualStrings: [String] = []) {
        recognizer = SFSpeechRecognizer(locale: locale)
        self.onDeviceOnly = onDeviceOnly
        self.contextualStrings = Array(contextualStrings.prefix(100))
    }

    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var supportsOnDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    static func supportedLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales().sorted {
            ($0.localizedString(forIdentifier: $0.identifier) ?? $0.identifier)
                < ($1.localizedString(forIdentifier: $1.identifier) ?? $1.identifier)
        }
    }

    /// Asks for speech recognition access. Returns true when granted.
    static func requestSpeechAccess() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
    }

    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() {
        lock.lock(); running = true; lock.unlock()
        startTask()
    }

    func stop() {
        lock.lock()
        running = false
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.append(buffer)
    }

    func append(_ sample: CMSampleBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.appendAudioSampleBuffer(sample)
    }

    /// Call often (for example from a timer) with whether the input is quiet now.
    /// Restarts an old task at a quiet moment, so no words are cut.
    func maintain(isQuiet: Bool) {
        lock.lock()
        let age = Date().timeIntervalSince(taskStart)
        let isRunning = running && task != nil
        lock.unlock()
        guard isRunning else { return }
        if age > Self.hardTaskLimit || (age > Self.softTaskLimit && isQuiet) {
            restart()
        }
    }

    func restart() {
        lock.lock()
        let r = request, t = task
        request = nil; task = nil
        generation += 1
        lock.unlock()
        r?.endAudio()
        t?.finish()
        startTask()
    }

    private func startTask() {
        guard let recognizer else {
            DispatchQueue.main.async { self.onError?("Speech recognition does not support this language.") }
            return
        }
        lock.lock()
        guard running else { lock.unlock(); return }
        generation += 1
        let gen = generation
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.contextualStrings = contextualStrings
        if #available(macOS 13, *) { req.addsPunctuation = false }
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = onDeviceOnly
        } else {
            req.requiresOnDeviceRecognition = false
        }
        request = req
        taskStart = Date()
        pendingNewTask = true
        lock.unlock()

        let t = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            self.lock.lock()
            let current = gen == self.generation
            self.lock.unlock()
            guard current else { return }

            if let result {
                let segs = result.bestTranscription.segments.map(\.substring)
                var words: [String] = []
                for s in segs { words.append(contentsOf: TextTokenizer.words(in: s)) }
                let text = result.bestTranscription.formattedString
                self.lock.lock()
                let isNew = self.pendingNewTask
                self.pendingNewTask = false
                self.lock.unlock()
                DispatchQueue.main.async { self.onUpdate?(Update(words: words, text: text, newTask: isNew)) }
                if result.isFinal { self.scheduleRestart(after: 0) }
            } else if let error {
                self.handle(error)
            }
        }
        lock.lock()
        if gen == generation { task = t } else { t.cancel() }
        lock.unlock()
    }

    private func handle(_ error: Error) {
        let ns = error as NSError
        // 1110: no speech detected; 216/203: task ended or was cancelled. These are normal; just restart.
        let quiet = [1110, 216, 203, 301].contains(ns.code)
        lock.lock()
        let now = Date()
        recentErrors = recentErrors.filter { now.timeIntervalSince($0) < 5 } + [now]
        let burst = recentErrors.count >= 4
        lock.unlock()
        if !quiet {
            NSLog("Lensline speech error: \(ns.domain) \(ns.code) \(ns.localizedDescription)")
            if burst {
                DispatchQueue.main.async { self.onError?(ns.localizedDescription) }
            }
        }
        scheduleRestart(after: burst ? 2 : 0.1)
    }

    private func scheduleRestart(after delay: TimeInterval) {
        lock.lock()
        let gen = generation
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillSame = gen == self.generation && self.running
            self.lock.unlock()
            if stillSame { self.restart() }
        }
    }
}
