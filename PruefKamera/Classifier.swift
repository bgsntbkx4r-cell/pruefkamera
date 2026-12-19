import Foundation
import ImageIO
import UIKit
import Vision

/// Ein angelerntes Beispielbild (nur die Metadaten, für Liste und Speicherung).
struct SampleInfo: Codable, Identifiable, Hashable {
    let id: UUID
    let label: Verdict
    let created: Date
}

/// Lernt direkt am Gerät. Die Prüfung ist eine Anomalie-Erkennung:
/// Jedes Feld des Prüfbildes wird mit demselben Feld aller iO-Teile verglichen.
/// Weicht ein Feld stärker ab als die Schwelle, ist das Teil niO.
/// Die Schwelle legen die angelernten niO-Teile fest; ohne niO-Teile gilt die Toleranz.
@MainActor
final class Classifier: ObservableObject {
    /// Raster der Felder (3 → 3 × 3).
    nonisolated static let grid = AnomalyEngine.grid

    @Published private(set) var samples: [SampleInfo] = []
    @Published private(set) var calibration: Calibration?
    @Published private(set) var calibrationMessage: String?
    /// Bekannt-Prüfung: Vergleich mit ALLEN angelernten Teilen (iO und niO).
    /// Weicht ein Bild stärker ab als die Schwelle, gilt es als unbekannt.
    @Published private(set) var knownCalibration: Calibration?
    @Published private(set) var isCalibrating = false

    // „Anomalie fein“ (Core/PatchEngine.swift)
    @Published private(set) var patchCalibration: PatchCalibration?
    @Published private(set) var patchMessage: String?
    @Published private(set) var isPreparingPatch = false
    /// Das Bildnetz aus dem App-Bundle; nil, wenn es in dieser Version fehlt.
    nonisolated static let patchNet: PatchNet? = {
        guard let url = Bundle.main.url(forResource: "PatchBackbone", withExtension: "mlmodelc") else { return nil }
        return try? PatchNet(compiledURL: url)
    }()
    private var patchFeatures: [UUID: PatchFeatures] = [:]
    private var patchFeatureSize = 0
    private var patchTask: Task<Void, Never>?

    private var prints: [UUID: PrintSet] = [:]
    private let directory = Storage.directory("SamplesV2")
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var calibrationTask: Task<Void, Never>?

    init() {
        // Bilder aus Version 0.2/0.3 passen nicht zum neuen Verfahren.
        try? FileManager.default.removeItem(at: Storage.directory("Samples"))
        load()
        recalibrate()
    }

    /// Nach einem Programmwechsel: alles aus dem (neu belegten) Ordner laden.
    func reloadFromDisk() {
        calibrationTask?.cancel()
        patchTask?.cancel()
        Storage.ensure(directory)
        samples = []
        prints = [:]
        patchFeatures = [:]
        patchFeatureSize = 0
        patchCalibration = nil
        patchMessage = nil
        calibration = nil
        knownCalibration = nil
        load()
        recalibrate()
    }

    func count(_ label: Verdict) -> Int {
        samples.filter { $0.label == label }.count
    }

    func thumbnailURL(_ sample: SampleInfo) -> URL {
        directory.appendingPathComponent("\(sample.id.uuidString).jpg")
    }

    /// ROI-Ausschnitt in guter Qualität für das Training (ab Version 0.5).
    func trainingImageURL(_ sample: SampleInfo) -> URL {
        directory.appendingPathComponent("\(sample.id.uuidString)_train.jpg")
    }

    /// Trainingsbilder je Klasse; Teile ohne Trainingsbild (aus 0.4) werden übersprungen.
    func trainingFiles() -> [String: [URL]] {
        var files: [String: [URL]] = [Verdict.io.rawValue: [], Verdict.nio.rawValue: []]
        for sample in samples {
            let url = trainingImageURL(sample)
            if FileManager.default.fileExists(atPath: url.path) {
                files[sample.label.rawValue, default: []].append(url)
            }
        }
        return files
    }

    private func printURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).prints")
    }

    func add(label: Verdict, prints set: PrintSet, image: CGImage) throws {
        let info = SampleInfo(id: UUID(), label: label, created: Date())
        let data = try NSKeyedArchiver.archivedData(withRootObject: set as NSArray, requiringSecureCoding: true)
        try data.write(to: printURL(info.id))
        if let jpeg = JPEG.data(from: image, maxSide: 240) {
            try? jpeg.write(to: thumbnailURL(info))
        }
        if let jpeg = JPEG.data(from: image, maxSide: 800, quality: 0.9) {
            try? jpeg.write(to: trainingImageURL(info))
        }
        samples.append(info)
        prints[info.id] = set
        saveIndex()
        recalibrate()
    }

    func remove(_ sample: SampleInfo) {
        removeFiles(sample)
        samples.removeAll { $0.id == sample.id }
        prints[sample.id] = nil
        patchFeatures[sample.id] = nil
        saveIndex()
        recalibrate()
    }

    func removeAll() {
        samples.forEach(removeFiles)
        samples.removeAll()
        prints.removeAll()
        patchFeatures.removeAll()
        saveIndex()
        recalibrate()
    }

    private func removeFiles(_ sample: SampleInfo) {
        try? FileManager.default.removeItem(at: printURL(sample.id))
        try? FileManager.default.removeItem(at: thumbnailURL(sample))
        try? FileManager.default.removeItem(at: trainingImageURL(sample))
    }

    /// Berechnet Streuung, Schwelle und Lernqualität neu (im Hintergrund).
    func recalibrate() {
        calibrationTask?.cancel()
        let io = samples.filter { $0.label == .io }.compactMap { prints[$0.id] }
        let nio = samples.filter { $0.label == .nio }.compactMap { prints[$0.id] }
        let tolerance = AppSettings.tolerance
        let unknownTolerance = AppSettings.unknownTolerance
        let all = io + nio

        recalibratePatch()
        guard io.count >= 2 else {
            calibration = nil
            knownCalibration = nil
            isCalibrating = false
            calibrationMessage = "Mindestens 2 iO-Teile anlernen, besser 10 oder mehr."
            return
        }
        isCalibrating = true
        calibrationTask = Task { [weak self] in
            let (result, known): (Result<Calibration, Error>, Calibration?) = await Task.detached(priority: .userInitiated) {
                let result = Result { try Classifier.calibrate(io: io, nio: nio, tolerance: tolerance) }
                let known = try? Classifier.calibrate(io: all, nio: [], tolerance: unknownTolerance)
                return (result, known)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isCalibrating = false
            self.knownCalibration = known
            switch result {
            case .success(let calibration):
                self.calibration = calibration
                self.calibrationMessage = nil
            case .failure(let error):
                self.calibration = nil
                self.calibrationMessage = error.localizedDescription
            }
        }
    }

    // MARK: Anomalie fein

    /// Berechnet die Merkmale der angelernten Teile (nur neue) und die Schwelle für „Anomalie fein“.
    /// Läuft nur, wenn dieses Werkzeug gewählt ist, weil das Bildnetz Rechenzeit kostet.
    func recalibratePatch() {
        patchTask?.cancel()
        guard AppSettings.tool == .patch else {
            isPreparingPatch = false
            return
        }
        guard let net = Self.patchNet else {
            patchCalibration = nil
            patchMessage = "Das Bildnetz fehlt in dieser App-Version."
            return
        }
        let size = AppSettings.patchSize
        if size != patchFeatureSize {
            patchFeatures = [:]
            patchFeatureSize = size
            patchCalibration = nil
        }
        let items: [(SampleInfo, URL)] = samples.compactMap { sample in
            let url = trainingImageURL(sample)
            return FileManager.default.fileExists(atPath: url.path) ? (sample, url) : nil
        }
        let ioCount = items.filter { $0.0.label == .io }.count
        guard ioCount >= 2 else {
            patchCalibration = nil
            isPreparingPatch = false
            patchMessage = "Mindestens 2 iO-Teile anlernen, besser 10 oder mehr (Teile aus Version 0.4 zählen nicht)."
            return
        }
        let cached = patchFeatures
        let areaRule = AppSettings.patchAreaRule
        let tolerance = areaRule ? AppSettings.patchFactor : AppSettings.tolerance
        let minArea: Double? = areaRule ? AppSettings.patchMinArea : nil
        isPreparingPatch = true
        patchTask = Task { [weak self] in
            // Kurz warten: Beim Ziehen eines Reglers kommt bei jedem Schritt ein neuer Aufruf.
            // Nur der letzte soll das Bildnetz rechnen lassen.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> ([UUID: PatchFeatures], Result<PatchCalibration, Error>?) in
                var features = cached
                for (sample, url) in items where features[sample.id] == nil {
                    // Abgebrochen: bisher berechnete Merkmale behalten, keine Schwelle berechnen.
                    if Task.isCancelled { return (features, nil) }
                    guard let image = Self.loadImage(url) else { continue }
                    features[sample.id] = try? net.features(image, size: size)
                }
                if Task.isCancelled { return (features, nil) }
                let io = items.filter { $0.0.label == .io }.compactMap { features[$0.0.id] }
                let nio = items.filter { $0.0.label == .nio }.compactMap { features[$0.0.id] }
                let result = Result { try PatchEngine.calibrate(io: io, nio: nio, tolerance: tolerance, size: size, minArea: minArea) }
                return (features, result)
            }
            // Wird diese Aufgabe abgebrochen (neuer Aufruf), auch die Rechnung im Hintergrund abbrechen.
            let (features, outcome) = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, size == self.patchFeatureSize else { return }
            // Merkmale hängen nicht von Toleranz oder Flächen-Regel ab: auch aus abgebrochenen
            // Rechnungen übernehmen, damit der nächste Aufruf sie nicht noch einmal rechnet.
            let current = Set(self.samples.map(\.id))
            for (id, feature) in features where current.contains(id) && self.patchFeatures[id] == nil {
                self.patchFeatures[id] = feature
            }
            guard !Task.isCancelled, let result = outcome else { return }
            self.isPreparingPatch = false
            switch result {
            case .success(let calibration):
                self.patchCalibration = calibration
                self.patchMessage = nil
            case .failure(let error):
                self.patchCalibration = nil
                self.patchMessage = error.localizedDescription
            }
        }
    }

    nonisolated static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: Speicherung

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(samples) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func load() {
        guard
            let data = try? Data(contentsOf: indexURL),
            let stored = try? JSONDecoder().decode([SampleInfo].self, from: data)
        else { return }

        for sample in stored {
            guard
                let printData = try? Data(contentsOf: printURL(sample.id)),
                let set = try? NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: VNFeaturePrintObservation.self,
                                                                         from: printData),
                set.count == 1 + Self.grid * Self.grid
            else { continue }
            samples.append(sample)
            prints[sample.id] = set
        }
    }

    // MARK: Rechnen (Logik in Core/Engine.swift)

    nonisolated static func tileRect(row: Int, col: Int, grid: Int, in base: CGRect) -> CGRect {
        AnomalyEngine.tileRect(row: row, col: col, grid: grid, in: base)
    }

    nonisolated static func calibrate(io: [PrintSet], nio: [PrintSet], tolerance: Double) throws -> Calibration {
        try AnomalyEngine.calibrate(io: io, nio: nio, tolerance: tolerance)
    }

    nonisolated static func classify(_ query: PrintSet, calibration: Calibration) throws -> Classification {
        try AnomalyEngine.classify(query, calibration: calibration)
    }
}
