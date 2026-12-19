import Foundation
import UIKit

/// Packt alles, was zur Beurteilung der App nötig ist, in eine ZIP-Datei:
/// angelernte Bilder mit Klasse, Einstellungen, Trainings- und Lernqualität, ROI und die Prüfhistorie.
@MainActor
enum Exporter {
    struct Options {
        var includeHistoryImages = true
        /// Name des aktiven Programms (für Dateiname und Übersicht).
        var programName = ""
        /// Nur niO-Prüfungen exportieren.
        var onlyNIO = false
        /// Zeitraum der Historie; nil = alles.
        var from: Date?
        var to: Date?
        var includeSamples = true

        func includes(_ record: InspectionRecord) -> Bool {
            if onlyNIO && record.verdict != .nio { return false }
            if let from, record.date < from { return false }
            if let to, record.date > to { return false }
            return true
        }
    }

    /// Für Dateinamen: nur Buchstaben, Ziffern und Bindestriche.
    nonisolated static func safeName(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = text.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let s = String(mapped).replacingOccurrences(of: "--", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "Programm" : String(s.prefix(40))
    }

    static func makeExport(model: AppModel, options: Options) async throws -> URL {
        let classifier = model.classifier
        let history = model.history
        let roi = model.roi

        let stamp = fileStamp(Date())
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? fm.removeItem(at: base)
        let exportName = "PruefKamera-\(safeName(options.programName))-\(stamp)"
        let root = base.appendingPathComponent(exportName, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // Liste der zu kopierenden Dateien (Quelle → Ziel), damit das Kopieren im Hintergrund laufen kann.
        var copies: [(URL, URL)] = []

        // Angelernte Bilder
        var sampleRows = ["id;klasse;angelernt_am;trainingsbild"]
        for sample in options.includeSamples ? classifier.samples : [] {
            let folder = "angelernt/\(sample.label.rawValue)"
            let train = classifier.trainingImageURL(sample)
            let source = fm.fileExists(atPath: train.path) ? train : classifier.thumbnailURL(sample)
            let name = "\(fileStamp(sample.created))_\(sample.id.uuidString.prefix(8)).jpg"
            copies.append((source, root.appendingPathComponent("\(folder)/\(name)")))
            sampleRows.append("\(sample.id.uuidString);\(sample.label.rawValue);\(iso(sample.created));\(folder)/\(name)")
        }

        // Historie
        var historyRows = ["zeit;ergebnis;werkzeug;sicherheit;dauer_ms;quelle;unbekannt;unter_io_schwelle;io_schwelle;abweichung;schwelle;positions_uebereinstimmung;bild;heatmap;ki_variante;ki_begruendung;ki_fehler;ki_bildzustand;ki_meldung"]
        var heatWrites: [(Data, URL)] = []
        for record in history.records where options.includes(record) {
            var heat = ""
            if let ratios = history.heatmap(record), let cg = HeatmapOverlay.image(ratios),
               let png = UIImage(cgImage: cg).pngData() {
                heat = "historie/\(fileStamp(record.date))_\(record.verdict.rawValue)_\(record.id.uuidString.prefix(8))_heatmap.png"
                heatWrites.append((png, root.appendingPathComponent(heat)))
            }
            var image = ""
            if options.includeHistoryImages, record.hasImage {
                let source = history.imageURL(record)
                if fm.fileExists(atPath: source.path) {
                    image = "historie/\(fileStamp(record.date))_\(record.verdict.rawValue)_\(record.id.uuidString.prefix(8)).jpg"
                    copies.append((source, root.appendingPathComponent(image)))
                }
            }
            historyRows.append([
                iso(record.date), record.verdict.rawValue, record.tool ?? "", num(record.confidence), "\(record.durationMs)", record.source,
                flag(record.unknown), flag(record.belowMinimum), num(record.minIOConfidence),
                num(record.anomalyScore), num(record.threshold), num(record.matchScore), image, heat, record.llmMode ?? "", csv(record.llmReason), csv(record.llmError), record.llmState ?? "", csv(record.llmHint),
            ].joined(separator: ";"))
        }

        // ROI-Referenzbild
        if fm.fileExists(atPath: roi.referenceURL.path) {
            copies.append((roi.referenceURL, root.appendingPathComponent("roi/referenzbild.jpg")))
        }

        // Übersicht
        let manifest = manifestJSON(model: model, options: options)
        let readme = """
        PrüfKamera Export \(stamp)

        uebersicht.json   Einstellungen, Werkzeug, ROI, Trainingsbericht, Lernqualität, Statistik
        angelernt.csv     alle angelernten Bilder mit Klasse
        angelernt/iO, angelernt/niO   die Bilder selbst (ROI-Ausschnitt)
        historie.csv      alle Prüfungen im FIFO-Speicher mit Bewertung
        historie/         Bilder der Prüfungen (falls mitexportiert) und Heatmaps (_heatmap.png)
        roi/              Referenzbild der Positionsnachführung
        """

        let copyList = copies
        let heatList = heatWrites
        let samplesCSV = sampleRows.joined(separator: "\n")
        let historyCSV = historyRows.joined(separator: "\n")
        let zipName = "\(exportName).zip"

        let zipURL = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let fm = FileManager.default
            for (source, target) in copyList {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                do {
                    try fm.copyItem(at: source, to: target)
                } catch {
                    // Die laufende Prüfung hat das älteste Bild inzwischen aus dem FIFO gelöscht.
                    // Das eine Bild fehlt dann im Export, der Rest wird trotzdem erstellt.
                    if fm.fileExists(atPath: source.path) { throw error }
                }
            }
            for (data, target) in heatList {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target)
            }
            try samplesCSV.write(to: root.appendingPathComponent("angelernt.csv"), atomically: true, encoding: .utf8)
            try historyCSV.write(to: root.appendingPathComponent("historie.csv"), atomically: true, encoding: .utf8)
            try manifest.write(to: root.appendingPathComponent("uebersicht.json"))
            try readme.write(to: root.appendingPathComponent("LIESMICH.txt"), atomically: true, encoding: .utf8)
            return try zip(directory: root, to: base.appendingPathComponent(zipName))
        }.value
        return zipURL
    }

    /// Erstellt eine ZIP-Datei mit Bordmitteln (NSFileCoordinator packt Ordner beim „Hochladen“ automatisch).
    nonisolated private static func zip(directory: URL, to target: URL) throws -> URL {
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [.forUploading], error: &coordinatorError) { zipped in
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: zipped, to: target)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
        return target
    }

    private static func manifestJSON(model: AppModel, options: Options) -> Data {
        let defaults = UserDefaults.standard
        var settings: [String: Any] = [:]
        let keys = [
            AppSettings.Key.tool, AppSettings.Key.patchSize, AppSettings.Key.patchAreaRule, AppSettings.Key.patchFactor, AppSettings.Key.patchMinArea, AppSettings.Key.llmServer, AppSettings.Key.llmModel, AppSettings.Key.llmSystem, AppSettings.Key.llmPrompt, AppSettings.Key.llmExamples, AppSettings.Key.llmExampleCount, AppSettings.Key.llmImageSize, AppSettings.Key.llmTimeout, AppSettings.Key.llmMode, AppSettings.Key.llmQuestion, AppSettings.Key.llmYesMeans, AppSettings.Key.llmPart, AppSettings.Key.camera, AppSettings.Key.zoom, AppSettings.Key.manualFocus,
            AppSettings.Key.lensPosition, AppSettings.Key.torchOn, AppSettings.Key.torchLevel,
            AppSettings.Key.tolerance, AppSettings.Key.minIOConfidence, AppSettings.Key.unknownCheck,
            AppSettings.Key.unknownTolerance, AppSettings.Key.fifoMax, AppSettings.Key.saveImages,
            AppSettings.Key.triggerInterval,
        ] + Augmentation.allCases.map(\.settingsKey)
        for key in keys {
            if let value = defaults.object(forKey: key) { settings[key] = value }
        }

        let roi = model.roi.config
        var manifest: [String: Any] = [
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
            "exportiert_am": iso(Date()),
            "geraet": deviceModel(),
            "ios": UIDevice.current.systemVersion,
            "einstellungen": settings,
            "roi": [
                "aktiv": roi.enabled, "nachfuehrung": roi.tracking, "nachfuehren_nach": roi.anchor.rawValue,
                "merkmal": ["x": roi.featureRect.minX, "y": roi.featureRect.minY,
                            "breite": roi.featureRect.width, "hoehe": roi.featureRect.height],
                "x": roi.rect.minX, "y": roi.rect.minY, "breite": roi.rect.width, "hoehe": roi.rect.height,
                "suchbereich": roi.searchMargin, "mindest_uebereinstimmung": roi.minScore,
                "referenzbild": model.roi.reference != nil,
            ],
            "angelernt": ["iO": model.classifier.count(.io), "niO": model.classifier.count(.nio)],
            "statistik": ["gesamt": model.stats.total, "iO": model.stats.io, "niO": model.stats.nio],
            "programm": options.programName,
            "filter": [
                "nur_niO": options.onlyNIO,
                "von": options.from.map(iso) ?? "",
                "bis": options.to.map(iso) ?? "",
                "angelernte_bilder": options.includeSamples,
            ] as [String: Any],
            "historie_eintraege": model.history.records.count,
        ]
        if let q = model.classifier.calibration?.quality {
            manifest["anomalie_lernqualitaet"] = [
                "richtig": q.correct, "gesamt": q.total, "schwelle": q.threshold,
                "io_max": q.ioMax, "nio_min": q.nioMin as Any,
            ]
        }
        if let p = model.classifier.patchCalibration {
            let q = p.quality
            manifest["anomalie_fein"] = [
                "raster": p.grid, "eingang_px": p.size, "stellen_gesammelt": p.bank.count, "heatmap_nullpunkt": p.baseline, "mindest_stellen": p.minCells as Any,
                "richtig": q.correct, "gesamt": q.total, "schwelle": q.threshold,
                "io_max": q.ioMax, "nio_min": q.nioMin as Any,
            ]
        }
        if let known = model.classifier.knownCalibration {
            manifest["bekannt_pruefung_schwelle"] = known.threshold
        }
        if let r = model.trainer.report {
            manifest["training"] = [
                "datum": iso(r.date), "training_genauigkeit": r.trainingAccuracy as Any,
                "validierung_genauigkeit": r.validationAccuracy as Any, "iO": r.ioCount, "niO": r.nioCount,
                "sekunden": r.seconds, "augmentation": r.augmentations,
            ]
        }
        let cleaned = manifest.mapValues { sanitize($0) }
        return (try? JSONSerialization.data(withJSONObject: cleaned, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Ersetzt fehlende Werte (nil) durch NSNull, damit JSONSerialization sie annimmt.
    private static func sanitize(_ value: Any) -> Any {
        if let dict = value as? [String: Any] { return dict.mapValues { sanitize($0) } }
        if let array = value as? [Any] { return array.map { sanitize($0) } }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else { return NSNull() }
            return sanitize(child.value)
        }
        if let d = value as? Double, !d.isFinite { return NSNull() }
        if let d = value as? CGFloat, !d.isFinite { return NSNull() }
        return value
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    nonisolated private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    nonisolated private static func fileStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: date)
    }

    private static func num(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.4f", value)
    }

    /// Freitext für die CSV: Zeilenumbrüche werden zu Leerzeichen, damit jede Prüfung eine Zeile bleibt.
    /// Enthält der Text Semikolon oder Anführungszeichen, wird er nach RFC 4180 in Anführungszeichen
    /// gesetzt (innere Anführungszeichen verdoppelt), damit Excel die Spalten nicht verschiebt.
    private static func csv(_ text: String?) -> String {
        let flat = (text ?? "")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        guard flat.contains(";") || flat.contains("\"") else { return flat }
        return "\"" + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func flag(_ value: Bool?) -> String {
        value == true ? "ja" : ""
    }
}
