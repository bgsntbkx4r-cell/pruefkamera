import CoreML
import CreateML
import Foundation
import Vision

/// Welches Werkzeug prüft.
enum InspectionTool: String, CaseIterable, Identifiable {
    /// Lernt, wie iO aussieht; meldet Abweichungen (ab Version 0.4).
    case anomaly
    /// Trainierter iO/niO-Klassifikator (Create ML, mit Augmentation).
    case classifier
    /// Anomalie je Bildstelle mit Bildnetz (PatchCore-Prinzip), mit feiner Heatmap (ab Version 0.11).
    case patch
    /// Bild-Sprachmodell auf dem PC (LM Studio) mit Prüfanweisung in normaler Sprache (ab Version 0.15).
    case llm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anomaly: return "Anomalie"
        case .classifier: return "Klassifizierung (trainiert)"
        case .patch: return "Anomalie fein (Heatmap)"
        case .llm: return "KI-Sprachmodell (PC)"
        }
    }
}

/// Ergebnis eines Trainings, zur Anzeige und Speicherung.
struct TrainingReport: Codable {
    let date: Date
    let trainingAccuracy: Double?
    let validationAccuracy: Double?
    let ioCount: Int
    let nioCount: Int
    let seconds: Double
    let augmentations: [String]
}

/// Datenaugmentation, die beim Training eingeschaltet werden kann.
enum Augmentation: String, CaseIterable, Identifiable {
    case exposure, blur, noise, crop, rotation, flip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: return "Helligkeit"
        case .blur: return "Unschärfe"
        case .noise: return "Rauschen"
        case .crop: return "Ausschnitt / Verschiebung"
        case .rotation: return "Drehung"
        case .flip: return "Spiegelung"
        }
    }

    var settingsKey: String { "aug_\(rawValue)" }
    var defaultOn: Bool { self != .flip }

    var option: MLImageClassifier.ImageAugmentationOptions {
        switch self {
        case .exposure: return .exposure
        case .blur: return .blur
        case .noise: return .noise
        case .crop: return .crop
        case .rotation: return .rotation
        case .flip: return .flip
        }
    }

    var isOn: Bool { UserDefaults.standard.bool(forKey: settingsKey) }
}

/// Trainiert direkt auf dem iPhone einen iO/niO-Klassifikator mit Apples Create ML:
/// Ein festes Bildmodell (Scene Print) liefert Merkmale, darauf wird eine logistische Regression trainiert.
/// Augmentation erzeugt dabei Varianten jedes Bildes, damit das Modell robuster gegen Licht und Lage wird.
@MainActor
final class Trainer: ObservableObject {
    @Published private(set) var isTraining = false
    @Published private(set) var report: TrainingReport?
    @Published private(set) var hasModel = false
    @Published var message: String?

    private(set) var model: VNCoreMLModel?

    private let directory = Storage.directory("Model")
    private var compiledURL: URL { directory.appendingPathComponent("Pruefmodell.mlmodelc") }
    private var rawURL: URL { directory.appendingPathComponent("Pruefmodell.mlmodel") }
    private var reportURL: URL { directory.appendingPathComponent("report.json") }

    init() {
        if let data = try? Data(contentsOf: reportURL) {
            report = try? JSONDecoder().decode(TrainingReport.self, from: data)
        }
        try? loadModel()
    }

    /// Nach einem Programmwechsel neu laden.
    func reloadFromDisk() {
        Storage.ensure(directory)
        message = nil
        if let data = try? Data(contentsOf: reportURL) {
            report = try? JSONDecoder().decode(TrainingReport.self, from: data)
        } else {
            report = nil
        }
        if (try? loadModel()) == nil {
            model = nil
            hasModel = false
        }
    }

    private func loadModel() throws {
        guard FileManager.default.fileExists(atPath: compiledURL.path) else {
            model = nil
            hasModel = false
            return
        }
        let mlModel = try MLModel(contentsOf: compiledURL)
        model = try VNCoreMLModel(for: mlModel)
        hasModel = true
    }

    /// files: Bild-URLs je Klasse („iO“, „niO“).
    func train(files: [String: [URL]]) async {
        guard !isTraining else { return }
        let ioCount = files[Verdict.io.rawValue]?.count ?? 0
        let nioCount = files[Verdict.nio.rawValue]?.count ?? 0
        guard ioCount >= 2, nioCount >= 2 else {
            message = "Für das Training mindestens je 2 iO- und niO-Teile anlernen, besser je 10 oder mehr."
            return
        }

        let selected = Augmentation.allCases.filter(\.isOn)
        var options: MLImageClassifier.ImageAugmentationOptions = []
        for augmentation in selected {
            options.insert(augmentation.option)
        }
        let names = selected.map(\.title)
        let raw = rawURL

        isTraining = true
        message = nil
        defer { isTraining = false }
        let start = Date()

        do {
            let (newReport, compiledTemp) = try await Task.detached(priority: .userInitiated) { () async throws -> (TrainingReport, URL) in
                let trained = try await ClassifierEngine.train(files: files, augmentation: options, rawURL: raw)
                let report = TrainingReport(
                    // Startzeit: Teile, die während des Trainings angelernt werden, sind nicht im Modell
                    // und sollen deshalb den Hinweis „neu trainieren“ auslösen.
                    date: start,
                    trainingAccuracy: trained.trainingAccuracy,
                    validationAccuracy: trained.validationAccuracy,
                    ioCount: ioCount,
                    nioCount: nioCount,
                    seconds: Date().timeIntervalSince(start),
                    augmentations: names
                )
                return (report, trained.compiledURL)
            }.value

            try? FileManager.default.removeItem(at: compiledURL)
            try FileManager.default.moveItem(at: compiledTemp, to: compiledURL)
            try loadModel()
            report = newReport
            if let data = try? JSONEncoder().encode(newReport) {
                try? data.write(to: reportURL, options: .atomic)
            }
        } catch {
            message = "Training fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    nonisolated static func classify(_ image: CGImage, model: VNCoreMLModel) throws -> Classification {
        try ClassifierEngine.classify(image, model: model)
    }
}
