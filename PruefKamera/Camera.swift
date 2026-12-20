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
    private var currentChoice: CameraChoice = .wide
    /// Spiegel von isLocked für die sessionQueue.
    private var isLockedFlag = false

    @Published private(set) var activeChoice: CameraChoice = .wide
    @Published private(set) var availableChoices: [CameraChoice] = [.wide]
    /// Kürzester Fokusabstand der aktiven Kamera in cm.
    @Published private(set) var minimumFocusCM: Double?
    private let ciContext = CIContext()

    private let lock = NSLock()
    /// Wartende Aufrufe von captureFrame mit dem Zeitpunkt des Aufrufs (Uhr der Kamera-Session).
    private var waiters: [UUID: (continuation: CheckedContinuation<CGImage?, Never>, requested: CMTime)] = [:]

    /// Aktuelle Zeit auf der Uhr, mit der die Kamera ihre Bilder stempelt.
    private func sessionNow() -> CMTime {
        CMClockGetTime(session.synchronizationClock ?? CMClockGetHostTimeClock())
    }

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
            self.configureLocked(choice: AppSettings.camera)
            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
            self.setStatus("Kamera läuft")
            self.applyTorchLocked(on: AppSettings.torchOn, level: AppSettings.torchLevel)
            self.restoreLockLater()
        }
    }

    /// Gespeicherte Fixierung wiederherstellen, nachdem Belichtung und Fokus sich eingestellt haben.
    private func restoreLockLater() {
        guard AppSettings.exposureLocked else { return }
        sessionQueue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard AppSettings.exposureLocked else { return }
            self?.setLocked(true, persist: false)
        }
    }

    /// Wechselt die Kamera (z. B. auf Makro). Fixierte Belichtung wird dabei aufgehoben.
    func selectCamera(_ choice: CameraChoice) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureLocked(choice: choice)
            self.applyTorchLocked(on: AppSettings.torchOn, level: AppSettings.torchLevel)
            self.restoreLockLater()
        }
    }

    /// Muss auf der sessionQueue laufen.
    private func configureLocked(choice: CameraChoice) {
        let available = CameraChoice.available()
        let choice = available.contains(choice) ? choice : .wide
        guard let device = AVCaptureDevice.default(choice.deviceType, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        else {
            setStatus("Kamera nicht verfügbar.")
            return
        }
        if self.device?.uniqueID == device.uniqueID, currentChoice == choice, !session.inputs.isEmpty {
            applyLensLocked()
            return
        }

        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        // Für Makro höher auflösen, weil anschließend digital ausgeschnitten wird.
        let preset: AVCaptureSession.Preset = choice == .macro ? .hd4K3840x2160 : .hd1920x1080
        if session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
        } else if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration()
            setStatus("Kamera konnte nicht gewechselt werden.")
            return
        }
        session.addInput(input)

        if !session.outputs.contains(output) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(output) {
                session.addOutput(output)
            }
        }
        // Hochformat, passend zur Anzeige.
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        session.commitConfiguration()

        self.device = device
        currentChoice = choice
        isLockedFlag = false
        applyLensLocked()

        let minFocus = device.minimumFocusDistance
        let choices = available
        DispatchQueue.main.async {
            self.isLocked = false
            self.activeChoice = choice
            self.availableChoices = choices
            self.minimumFocusCM = minFocus > 0 ? Double(minFocus) / 10 : nil
        }
    }

    // MARK: Zoom und Fokus

    /// Übernimmt Zoom und manuellen Fokus aus den Einstellungen.
    func applyLens() {
        sessionQueue.async { [weak self] in self?.applyLensLocked() }
    }

    /// Muss auf der sessionQueue laufen.
    private func applyLensLocked() {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
            // Makro: Ultraweitwinkel (0,5×) auf 1×-Bildwinkel ausschneiden, wie die Kamera-App.
            let base: CGFloat = currentChoice == .macro ? 2.0 : 1.0
            let wanted = base * CGFloat(AppSettings.zoom)
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 15)
            device.videoZoomFactor = min(max(wanted, 1), maxZoom)

            if AppSettings.manualFocus, device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: Float(min(max(AppSettings.lensPosition, 0), 1)),
                                          completionHandler: nil)
            } else if !isLockedFlag, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        } catch {
            setStatus("Zoom/Fokus konnte nicht eingestellt werden.")
        }
    }

    // MARK: Einzelbild

    /// Liefert das nächste Kamerabild, das nach dem Aufruf entsteht.
    /// So zeigt das Bild sicher den Zustand nach dem Trigger. Nach 2 s ohne Bild: nil.
    func captureFrame() async -> CGImage? {
        let id = UUID()
        let requested = sessionNow()
        return await withCheckedContinuation { continuation in
            lock.lock()
            waiters[id] = (continuation, requested)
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
        waiter?.continuation.resume(returning: image)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Nur Bilder, deren Belichtung nach dem Trigger begonnen hat. Ältere Bilder aus der
        // Pipeline könnten noch das vorige oder ein bewegtes Teil zeigen.
        let stamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lock.lock()
        let pending = waiters.filter { !stamp.isValid || CMTimeCompare(stamp, $0.value.requested) >= 0 }
        for id in pending.keys { waiters.removeValue(forKey: id) }
        lock.unlock()
        guard !pending.isEmpty else { return }

        var image: CGImage?
        if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            image = ciContext.createCGImage(ciImage, from: ciImage.extent)
        }
        for waiter in pending.values {
            waiter.continuation.resume(returning: image)
        }
    }

    // MARK: Belichtung, Fokus, Weißabgleich

    /// Fixiert die aktuellen Werte, damit jede Aufnahme gleich aussieht.
    /// `persist`: als Einstellung des Programms merken (wird nach Neustart und Kamerawechsel wiederhergestellt).
    func setLocked(_ locked: Bool, persist: Bool = true) {
        if persist {
            UserDefaults.standard.set(locked, forKey: AppSettings.Key.exposureLocked)
            if !locked { UserDefaults.standard.removeObject(forKey: AppSettings.Key.exposureValues) }
        }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if locked {
                    // Beim Wiederherstellen dieselben Werte wie beim Fixieren einstellen,
                    // nicht die, auf die sich die Automatik gerade eingestellt hat.
                    let restored = !persist && self.applyStoredValues(device)
                    if !restored {
                        if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                        if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                        if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                    }
                    if persist { self.storeValues(device) }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                    if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
                device.unlockForConfiguration()
                self.isLockedFlag = locked
                DispatchQueue.main.async { self.isLocked = locked }
            } catch {
                self.setStatus("Kamera-Einstellung fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    /// Speichert die aktuellen Werte der Kamera zur Fixierung (Muss auf der sessionQueue laufen).
    private func storeValues(_ device: AVCaptureDevice) {
        let gains = device.deviceWhiteBalanceGains
        let values: [String: Any] = [
            "camera": currentChoice.rawValue,
            "duration": device.exposureDuration.seconds,
            "iso": Double(device.iso),
            "red": Double(gains.redGain),
            "green": Double(gains.greenGain),
            "blue": Double(gains.blueGain),
            "lens": Double(device.lensPosition),
        ]
        UserDefaults.standard.set(values, forKey: AppSettings.Key.exposureValues)
    }

    /// Stellt gespeicherte Werte ein, wenn sie zur aktiven Kamera gehören. Muss auf der sessionQueue laufen,
    /// mit lockForConfiguration. Gibt false zurück, wenn keine passenden Werte vorliegen.
    private func applyStoredValues(_ device: AVCaptureDevice) -> Bool {
        guard
            let values = UserDefaults.standard.dictionary(forKey: AppSettings.Key.exposureValues),
            values["camera"] as? String == currentChoice.rawValue,
            let duration = values["duration"] as? Double, duration > 0,
            let iso = values["iso"] as? Double,
            let red = values["red"] as? Double, let green = values["green"] as? Double, let blue = values["blue"] as? Double,
            let lens = values["lens"] as? Double
        else { return false }

        if device.isExposureModeSupported(.custom) {
            let format = device.activeFormat
            let minD = format.minExposureDuration.seconds, maxD = format.maxExposureDuration.seconds
            let d = CMTime(seconds: min(max(duration, minD), maxD), preferredTimescale: 1_000_000_000)
            let i = Float(min(max(iso, Double(format.minISO)), Double(format.maxISO)))
            device.setExposureModeCustom(duration: d, iso: i, completionHandler: nil)
        } else if device.isExposureModeSupported(.locked) {
            device.exposureMode = .locked
        }

        if device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            let maxGain = device.maxWhiteBalanceGain
            func clamp(_ v: Double) -> Float { min(max(Float(v), 1), maxGain) }
            let gains = AVCaptureDevice.WhiteBalanceGains(redGain: clamp(red), greenGain: clamp(green), blueGain: clamp(blue))
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        } else if device.isWhiteBalanceModeSupported(.locked) {
            device.whiteBalanceMode = .locked
        }

        // Manueller Fokus hat Vorrang (wird von applyLens eingestellt).
        if !AppSettings.manualFocus {
            if device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: Float(min(max(lens, 0), 1)), completionHandler: nil)
            } else if device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
        }
        return true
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

/// Wählbare Kameras des iPhones (Rückseite).
enum CameraChoice: String, CaseIterable, Identifiable {
    case wide
    case ultraWide
    case telephoto
    case macro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wide: return "Weitwinkel (1×)"
        case .ultraWide: return "Ultraweitwinkel (0,5×)"
        case .telephoto: return "Tele"
        case .macro: return "Makro (Nahaufnahme)"
        }
    }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .wide: return .builtInWideAngleCamera
        case .ultraWide, .macro: return .builtInUltraWideCamera
        case .telephoto: return .builtInTelephotoCamera
        }
    }

    /// Kameras, die dieses iPhone hat.
    static func available() -> [CameraChoice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        )
        let types = Set(discovery.devices.map(\.deviceType))
        return allCases.filter { types.contains($0.deviceType) }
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
