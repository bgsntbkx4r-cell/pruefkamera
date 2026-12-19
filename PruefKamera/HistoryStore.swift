import Foundation
import UIKit

/// Ein Eintrag der Prüfhistorie.
struct InspectionRecord: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    let verdict: Verdict
    let confidence: Double
    let durationMs: Int
    /// Wer die Prüfung ausgelöst hat, z. B. „Simulation“ oder später „SPS“.
    let source: String
    let hasImage: Bool
    /// Verwendete ROI (normiert) nach der Nachführung, falls eine ROI aktiv war.
    var roiRect: CGRect? = nil
    /// Übereinstimmung der Positionssuche (−1…1), falls die Nachführung aktiv war.
    var matchScore: Double? = nil
    /// Anomalie-Wert und Schwelle der Bewertung.
    var anomalyScore: Double? = nil
    var threshold: Double? = nil
    /// Auffälligster Bereich (normiert) bei niO.
    var defectRect: CGRect? = nil
    /// true: Werkzeug sagte iO, aber unter der eingestellten iO-Mindestsicherheit → niO.
    var belowMinimum: Bool? = nil
    /// true: Bild ähnelt keinem angelernten Teil (Bekannt-Prüfung) → niO.
    var unknown: Bool? = nil
    /// Abweichung je Rasterfeld relativ zur Schwelle (Heatmap), zeilenweise.
    var heatmap: [Double]? = nil
    var minIOConfidence: Double? = nil
    /// „Anomalie fein“: Seitenlänge der feinen Heatmap; die Werte liegen in einer eigenen Datei.
    var heatmapGrid: Int? = nil
    /// Verwendetes Prüfwerkzeug.
    var tool: String? = nil
    /// Gefundenes Positions-Merkmal (normiert), falls nach Merkmal nachgeführt wurde.
    var featureRect: CGRect? = nil
    /// Flächen-Regel: größte auffällige Fläche und Mindestfläche (Anteil der ROI).
    var anomalyArea: Double? = nil
    var minArea: Double? = nil
    /// Drehung der ROI (Bogenmaß, im Uhrzeigersinn), falls die Nachführung eine Drehung gefunden hat.
    var roiAngle: Double? = nil
    /// KI-Sprachmodell: Begründung, Variante („Anweisung“ / „mit N Beispielen“) und Fehlermeldung.
    var llmReason: String? = nil
    var llmMode: String? = nil
    var llmError: String? = nil
    /// false: Der KI-Server hat keine Wahrscheinlichkeit geliefert, „confidence“ ist dann ohne Bedeutung.
    var llmConfidenceKnown: Bool? = nil
    /// KI-Sprachmodell: Bildzustand (Rohwert aus ImageState) und Meldung für den Bediener.
    var llmState: String? = nil
    var llmHint: String? = nil
}

/// FIFO-Speicher: hält höchstens `AppSettings.fifoMax` Einträge.
/// Ist er voll, wird der älteste Eintrag samt Bild gelöscht.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var records: [InspectionRecord] = []

    private let directory = Storage.directory("History")
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    init() {
        load()
    }

    /// Nach einem Programmwechsel neu laden.
    func reloadFromDisk() {
        Storage.ensure(directory)
        records = []
        load()
    }

    func imageURL(_ record: InspectionRecord) -> URL {
        directory.appendingPathComponent("\(record.id.uuidString).jpg")
    }

    func thumbnailURL(_ record: InspectionRecord) -> URL {
        directory.appendingPathComponent("\(record.id.uuidString)_t.jpg")
    }

    /// Feine Heatmap: ein Byte je Stelle, Wert = Abweichung / Schwelle × 100 (max. 2,55).
    func heatURL(_ record: InspectionRecord) -> URL {
        directory.appendingPathComponent("\(record.id.uuidString)_heat.bin")
    }

    /// Heatmap eines Eintrags: grob aus dem Index oder fein aus der eigenen Datei.
    func heatmap(_ record: InspectionRecord) -> [Double]? {
        if let ratios = record.heatmap { return ratios }
        guard let grid = record.heatmapGrid, let data = try? Data(contentsOf: heatURL(record)),
              data.count == grid * grid else { return nil }
        return data.map { Double($0) / 100 }
    }

    nonisolated static func encodeHeat(_ ratios: [Double]) -> Data {
        Data(ratios.map { UInt8(min(max($0 * 100, 0), 255).rounded()) })
    }

    func add(_ record: InspectionRecord, image: CGImage?, fineHeatmap: [Double]? = nil) {
        if let fineHeatmap {
            try? Self.encodeHeat(fineHeatmap).write(to: heatURL(record))
        }
        if let image {
            if let full = JPEG.data(from: image, quality: 0.8) {
                try? full.write(to: imageURL(record))
            }
            if let thumb = JPEG.data(from: image, maxSide: 160) {
                try? thumb.write(to: thumbnailURL(record))
            }
        }
        records.append(record)
        trim()
    }

    /// Kürzt auf die eingestellte Größe und speichert.
    func trim() {
        let maxCount = AppSettings.fifoMax
        while records.count > maxCount {
            deleteFiles(records.removeFirst())
        }
        save()
    }

    func clear() {
        records.forEach(deleteFiles)
        records.removeAll()
        save()
    }

    private func deleteFiles(_ record: InspectionRecord) {
        try? FileManager.default.removeItem(at: imageURL(record))
        try? FileManager.default.removeItem(at: thumbnailURL(record))
        try? FileManager.default.removeItem(at: heatURL(record))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func load() {
        guard
            let data = try? Data(contentsOf: indexURL),
            let stored = try? JSONDecoder().decode([InspectionRecord].self, from: data)
        else { return }
        records = stored
    }
}
