import AVFoundation
import SwiftUI
import UIKit

/// Verwaltet die Kamera-Session. In späteren Schritten kommen hier feste Belichtung,
/// fester Fokus und die Bildaufnahme für die Prüfung dazu.
final class CameraModel: ObservableObject {
    let session = AVCaptureSession()
    @Published var status = "Kamera wird gestartet …"

    private let queue = DispatchQueue(label: "de.pruefkamera.camera")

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
        queue.async { [weak self] in
            guard let self else { return }

            if self.session.inputs.isEmpty {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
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
                self.session.commitConfiguration()
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.setStatus("Kamera läuft")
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
