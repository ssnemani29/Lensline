@preconcurrency import AVFoundation
import Observation
import SwiftUI
import Vision

/// Uses the camera and Vision face detection to check framing: in frame, centered, good distance, facing the camera.
@MainActor
@Observable
final class FramingMonitor {
    enum Issue: Equatable {
        case none, noFace, offCenter, tooClose, tooFar, turnedAway
        var cue: String? {
            switch self {
            case .none: return nil
            case .noFace: return "Move into the frame"
            case .offCenter: return "Center yourself in the frame"
            case .tooClose: return "Sit back a little"
            case .tooFar: return "Come a little closer"
            case .turnedAway: return "Face the camera"
            }
        }
    }

    private(set) var issue: Issue = .none
    private(set) var isRunning = false
    private(set) var errorMessage: String?
    private(set) var goodFrames = 0
    private(set) var totalFrames = 0

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let analyzer = FrameAnalyzer()

    var score: Double? { totalFrames > 0 ? Double(goodFrames) / Double(totalFrames) : nil }

    func start() async {
        guard !isRunning else { return }
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: granted = true
        case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .video)
        default: granted = false
        }
        guard granted else {
            errorMessage = "Camera access is off. Turn it on in System Settings › Privacy & Security › Camera."
            return
        }
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else {
            errorMessage = "No camera found."
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .medium
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(analyzer, queue: analyzer.queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        analyzer.onResult = { [weak self] issue in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isRunning else { return }
                    self.issue = issue
                    self.totalFrames += 1
                    if issue == .none { self.goodFrames += 1 }
                }
            }
        }
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
        isRunning = true
        goodFrames = 0
        totalFrames = 0
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        analyzer.onResult = nil
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
        issue = .none
    }
}

final class FrameAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "lensline.framing")
    var onResult: ((FramingMonitor.Issue) -> Void)?
    private var last = Date.distantPast

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(last) > 0.4, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        last = now
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, options: [:]).perform([req])
        guard let face = (req.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width }) else {
            onResult?(.noFace); return
        }
        let box = face.boundingBox
        let issue: FramingMonitor.Issue
        if abs(box.midX - 0.5) > 0.18 || box.midY < 0.3 || box.midY > 0.85 { issue = .offCenter }
        else if box.height > 0.62 { issue = .tooClose }
        else if box.height < 0.16 { issue = .tooFar }
        else if let yaw = face.yaw?.doubleValue, abs(yaw) > 0.45 { issue = .turnedAway }
        else { issue = .none }
        onResult?(issue)
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        // Not mirrored: this is what the other people on the call see.
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = v.bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer?.addSublayer(preview)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
