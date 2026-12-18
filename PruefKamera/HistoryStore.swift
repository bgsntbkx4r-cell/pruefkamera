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

    func imageURL(_ record: InspectionRecord) -> URL {
        directory.appendingPathComponent("\(record.id.uuidString).jpg")
    }

    func thumbnailURL(_ record: InspectionRecord) -> URL {
        directory.appendingPathComponent("\(record.id.uuidString)_t.jpg")
    }

    func add(_ record: InspectionRecord, image: CGImage?) {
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
