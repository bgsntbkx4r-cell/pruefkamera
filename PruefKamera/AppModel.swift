import Foundation
import UIKit

/// Zähler für die Statistik. Unabhängig vom FIFO-Speicher, damit die Zahlen nicht mitschrumpfen.
struct Stats: Codable {
    var total = 0
    var io = 0
    var nio = 0

    var nioRate: Double { total > 0 ? Double(nio) / Double(total) : 0 }
}

/// Steuert Anlernen und Prüfen. `trigger(source:)` ist der zentrale Einstieg für jede Prüfung,
/// egal ob vom Knopf „Trigger simulieren“ oder später von der SPS.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var lastRecord: InspectionRecord?
    @Published private(set) var lastImage: UIImage?
    /// ROI der letzten Prüfung, nach der Nachführung (für die Anzeige im Live-Bild).
    @Published private(set) var lastROI: CGRect?
    @Published private(set) var isBusy = false
    @Published var info: String?
    @Published var error: String?
    @Published private(set) var stats: Stats

    let camera: CameraModel
    let classifier: Classifier
    let history: HistoryStore
    let roi: ROIStore

    private static let statsKey = "stats"

    init(camera: CameraModel, classifier: Classifier, history: HistoryStore, roi: ROIStore) {
        self.camera = camera
        self.classifier = classifier
        self.history = history
        self.roi = roi
        if let data = UserDefaults.standard.data(forKey: Self.statsKey),
           let stored = try? JSONDecoder().decode(Stats.self, from: data) {
            stats = stored
        } else {
            stats = Stats()
        }
    }

    // MARK: Prüfen

    @discardableResult
    func trigger(source: String) async -> InspectionRecord? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }

        let start = Date()
        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return nil
        }
        let samples = classifier.snapshot()
        let tolerance = AppSettings.tolerance
        let roiConfig = roi.config
        let reference = roi.reference

        do {
            let (result, roiResult) = try await Task.detached(priority: .userInitiated) {
                let roiResult = ROIProcessor.apply(image, config: roiConfig, reference: reference)
                // Teil im Suchbereich nicht gefunden → niO, ohne Klassifizierung.
                guard roiResult.found else {
                    return (Classification(verdict: .nio, confidence: 1), roiResult)
                }
                let featurePrint = try FeaturePrinter.make(roiResult.image)
                let result = try Classifier.classify(featurePrint, samples: samples, tolerance: tolerance)
                return (result, roiResult)
            }.value

            let durationMs = Int(Date().timeIntervalSince(start) * 1000)
            let record = InspectionRecord(
                id: UUID(),
                date: Date(),
                verdict: result.verdict,
                confidence: result.confidence,
                durationMs: durationMs,
                source: source,
                hasImage: AppSettings.saveImages,
                roiRect: roiResult.rect,
                matchScore: roiResult.score
            )
            count(result.verdict)
            history.add(record, image: AppSettings.saveImages ? image : nil)
            lastRecord = record
            lastImage = UIImage(cgImage: image)
            lastROI = roiResult.rect
            if roiResult.found {
                error = nil
            } else {
                error = "Teil im Suchbereich nicht gefunden (Übereinstimmung \(AppModel.percent(roiResult.score)))."
            }
            return record
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    private func count(_ verdict: Verdict) {
        stats.total += 1
        if verdict == .io { stats.io += 1 } else { stats.nio += 1 }
        saveStats()
    }

    func resetStats() {
        stats = Stats()
        lastRecord = nil
        lastImage = nil
        lastROI = nil
        saveStats()
    }

    private func saveStats() {
        if let data = try? JSONEncoder().encode(stats) {
            UserDefaults.standard.set(data, forKey: Self.statsKey)
        }
    }

    // MARK: Anlernen

    func teach(_ label: Verdict) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return
        }
        let roiConfig = roi.config
        let reference = roi.reference
        do {
            let (featurePrint, cropped) = try await Task.detached(priority: .userInitiated) {
                let roiResult = ROIProcessor.apply(image, config: roiConfig, reference: reference)
                guard roiResult.found else {
                    throw AppError(message: "Teil im Suchbereich nicht gefunden (Übereinstimmung \(AppModel.percent(roiResult.score))). Nicht angelernt.")
                }
                return (try FeaturePrinter.make(roiResult.image), roiResult.image)
            }.value
            try classifier.add(label: label, print: featurePrint, image: cropped)
            error = nil
            info = "\(label.rawValue)-Teil angelernt (\(classifier.count(label)) insgesamt)."
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: ROI

    /// Nimmt das aktuelle Kamerabild als Referenz für die Positionssuche auf.
    func captureReference() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return
        }
        roi.setReference(image)
        lastROI = nil
        error = nil
        info = "Referenzbild gespeichert."
    }

    nonisolated static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        return "\(Int((value * 100).rounded())) %"
    }
}
