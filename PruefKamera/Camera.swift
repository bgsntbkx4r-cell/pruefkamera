import AVFoundation
import CoreImage
import SwiftUI
import UIKit

/// Verwaltet die Kamera: Live-Bild, Aufnahme eines frischen Einzelbildes,
/// Fixieren von Belichtung/Fokus/Weißabgleich und das iPhone-Licht.
final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Breite/Höhe der Kamerabilder im Hochformat (1080 × 1920).
    static let frameAspect: CGFloat = 9.0 / 16.0

    let session = AVCaptureSession()
    @Published var status = "Kamera wird gestartet …"
    @Published var isLocked = false
    @Published var isRunning = false

    private let sessionQueue = DispatchQueue(label: "de.pruefkamera.camera")
    private let videoQueue = DispatchQueue(label: "de.pruefkamera.video")
    private let output = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private let ciContext = CIContext()

    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]

    // MARK: Start

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.configureAndRun()
                } else {
                    self?.setStatus("Kein Kamerazugriff. Bitte in den Einstellungen erlauben.")
                }
            }
        default:
            setStatus("Kein Kamerazugriff. Bitte in den Einstellungen erlauben.")
        }
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { self.status = text }
    }

    private func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            if self.session.inputs.isEmpty {
                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.hd1920x1080) {
                    self.session.sessionPreset = .hd1920x1080
                }
                guard
                    let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                    let input = try? AVCaptureDeviceInput(device: device),
                    self.session.canAddInput(input)
                else {
                    self.session.commitConfiguration()
                    self.setStatus("Kamera nicht verfügbar.")
                    return
                }
                self.session.addInput(input)

                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                self.output.alwaysDiscardsLateVideoFrames = true
                self.output.setSampleBufferDelegate(self, queue: self.videoQueue)
                if self.session.canAddOutput(self.output) {
                    self.session.addOutput(self.output)
                }
                // Hochformat, passend zur Anzeige.
                if let connection = self.output.connection(with: .video),
                   connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                }
                self.session.commitConfiguration()
                self.device = device
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
            self.setStatus("Kamera läuft")
            self.applyTorchLocked(on: AppSettings.torchOn, level: AppSettings.torchLevel)
        }
    }

    // MARK: Einzelbild

    /// Liefert das nächste Kamerabild, das nach dem Aufruf entsteht.
    /// So zeigt das Bild sicher den Zustand nach dem Trigger. Nach 2 s ohne Bild: nil.
    func captureFrame() async -> CGImage? {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            lock.lock()
            waiters[id] = continuation
            lock.unlock()
            videoQueue.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.resumeWaiter(id, with: nil)
            }
        }
    }

    private func resumeWaiter(_ id: UUID, with image: CGImage?) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: id)
        lock.unlock()
        waiter?.resume(returning: image)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        guard !pending.isEmpty else { return }

        var image: CGImage?
        if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            image = ciContext.createCGImage(ciImage, from: ciImage.extent)
        }
        for waiter in pending.values {
            waiter.resume(returning: image)
        }
    }

    // MARK: Belichtung, Fokus, Weißabgleich

    /// Fixiert die aktuellen Werte, damit jede Aufnahme gleich aussieht.
    func setLocked(_ locked: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if locked {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                    if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                    if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.isLocked = locked }
            } catch {
                self.setStatus("Kamera-Einstellung fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Licht

    func setTorch(on: Bool, level: Double) {
        sessionQueue.async { [weak self] in
            self?.applyTorchLocked(on: on, level: level)
        }
    }

    /// Muss auf der sessionQueue laufen.
    private func applyTorchLocked(on: Bool, level: Double) {
        guard let device, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            if on {
                let clamped = Float(min(max(level, 0.05), 1.0))
                try device.setTorchModeOn(level: clamped)
            } else {
                device.torchMode = .off
            }
            device.unlockForConfiguration()
        } catch {
            setStatus("Licht konnte nicht geschaltet werden.")
        }
    }
}

/// Zeigt das Live-Bild einer AVCaptureSession in SwiftUI an.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
