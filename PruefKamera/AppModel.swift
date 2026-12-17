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
    @Published private(set) var isBusy = false
    @Published var info: String?
    @Published var error: String?
    @Published private(set) var stats: Stats

    let camera: CameraModel
    let classifier: Classifier
    let history: HistoryStore

    private static let statsKey = "stats"

    init(camera: CameraModel, classifier: Classifier, history: HistoryStore) {
        self.camera = camera
        self.classifier = classifier
        self.history = history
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

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let featurePrint = try FeaturePrinter.make(image)
                return try Classifier.classify(featurePrint, samples: samples, tolerance: tolerance)
            }.value

            let durationMs = Int(Date().timeIntervalSince(start) * 1000)
            let record = InspectionRecord(
                id: UUID(),
                date: Date(),
                verdict: result.verdict,
                confidence: result.confidence,
                durationMs: durationMs,
                source: source,
                hasImage: AppSettings.saveImages
            )
            count(result.verdict)
            history.add(record, image: AppSettings.saveImages ? image : nil)
            lastRecord = record
            lastImage = UIImage(cgImage: image)
            error = nil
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
        do {
            let featurePrint = try await Task.detached(priority: .userInitiated) {
                try FeaturePrinter.make(image)
            }.value
            try classifier.add(label: label, print: featurePrint, image: image)
            error = nil
            info = "\(label.rawValue)-Teil angelernt (\(classifier.count(label)) insgesamt)."
        } catch {
            self.error = error.localizedDescription
        }
    }
}
