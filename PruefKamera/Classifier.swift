import Foundation
import UIKit
import Vision

/// Ein angelerntes Beispielbild (nur die Metadaten, für Liste und Speicherung).
struct SampleInfo: Codable, Identifiable, Hashable {
    let id: UUID
    let label: Verdict
    let created: Date
}

/// Merkmalsvektoren eines Bildes: Index 0 = ganze ROI, danach die Rasterfelder zeilenweise.
typealias PrintSet = [VNFeaturePrintObservation]

/// Ergebnis der Klassifizierung.
struct Classification {
    let verdict: Verdict
    /// 0,5 … 1,0: 50 % = genau auf der Schwelle, 100 % = weit davon entfernt.
    let confidence: Double
    /// Anomalie-Wert: wie stark das auffälligste Feld von den iO-Teilen abweicht (1 ≈ typische iO-Streuung).
    let score: Double
    let threshold: Double
    /// Auffälligstes Rasterfeld (0 … grid²−1), nil wenn die ganze ROI am auffälligsten war.
    let worstTile: Int?
}

/// Wie gut sich die angelernten Teile trennen lassen (Kreuzvalidierung: jedes Teil wird
/// gegen die übrigen geprüft).
struct LearnQuality {
    let correct: Int
    let total: Int
    let ioMax: Double
    let nioMin: Double?
    let threshold: Double

    var separated: Bool { nioMin.map { $0 > ioMax } ?? true }
}

/// Aus den angelernten Teilen berechnete Grundlage für die Prüfung.
struct Calibration {
    let ioReference: [PrintSet]
    /// Typische Streuung der iO-Teile je Feld, zum Normieren der Abstände.
    let spread: [Double]
    let threshold: Double
    let quality: LearnQuality
}

/// Erzeugt Merkmalsvektoren (Feature Prints) mit Apples Vision-Framework.
enum FeaturePrinter {
    static func make(_ image: CGImage) throws -> VNFeaturePrintObservation {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else {
            throw AppError(message: "Bildmerkmale konnten nicht berechnet werden.")
        }
        return observation
    }

    /// Ganze ROI plus grid × grid Felder.
    static func makeSet(_ image: CGImage, grid: Int) throws -> PrintSet {
        var prints = [try make(image)]
        guard grid > 1 else { return prints }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for row in 0..<grid {
            for col in 0..<grid {
                let rect = Classifier.tileRect(row: row, col: col, grid: grid, in: bounds).integral
                guard let tile = image.cropping(to: rect) else {
                    throw AppError(message: "Bildfeld konnte nicht ausgeschnitten werden.")
                }
                prints.append(try make(tile))
            }
        }
        return prints
    }
}

/// Lernt direkt am Gerät. Die Prüfung ist eine Anomalie-Erkennung:
/// Jedes Feld des Prüfbildes wird mit demselben Feld aller iO-Teile verglichen.
/// Weicht ein Feld stärker ab als die Schwelle, ist das Teil niO.
/// Die Schwelle legen die angelernten niO-Teile fest; ohne niO-Teile gilt die Toleranz.
@MainActor
final class Classifier: ObservableObject {
    /// Raster der Felder (3 → 3 × 3).
    nonisolated static let grid = 3

    @Published private(set) var samples: [SampleInfo] = []
    @Published private(set) var calibration: Calibration?
    @Published private(set) var calibrationMessage: String?
    @Published private(set) var isCalibrating = false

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
        saveIndex()
        recalibrate()
    }

    func removeAll() {
        samples.forEach(removeFiles)
        samples.removeAll()
        prints.removeAll()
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

        guard io.count >= 2 else {
            calibration = nil
            isCalibrating = false
            calibrationMessage = "Mindestens 2 iO-Teile anlernen, besser 10 oder mehr."
            return
        }
        isCalibrating = true
        calibrationTask = Task { [weak self] in
            let result: Result<Calibration, Error> = await Task.detached(priority: .userInitiated) {
                Result { try Classifier.calibrate(io: io, nio: nio, tolerance: tolerance) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isCalibrating = false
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

    // MARK: Rechnen

    nonisolated static func tileRect(row: Int, col: Int, grid: Int, in base: CGRect) -> CGRect {
        let w = base.width / CGFloat(grid)
        let h = base.height / CGFloat(grid)
        return CGRect(x: base.minX + CGFloat(col) * w, y: base.minY + CGFloat(row) * h, width: w, height: h)
    }

    nonisolated static func calibrate(io: [PrintSet], nio: [PrintSet], tolerance: Double) throws -> Calibration {
        let fields = io[0].count

        // Streuung je Feld: mittlerer Abstand jedes iO-Teils zu seinem nächsten iO-Nachbarn.
        var spread = [Double](repeating: 0, count: fields)
        for t in 0..<fields {
            var total = 0.0
            for i in io.indices {
                var best = Double.infinity
                for j in io.indices where j != i {
                    let d = try distance(io[i][t], io[j][t])
                    best = min(best, d)
                }
                total += best
            }
            spread[t] = max(total / Double(io.count), 1e-4)
        }

        // Kreuzvalidierung: jedes iO-Teil gegen die übrigen iO-Teile, jedes niO-Teil gegen alle iO-Teile.
        var ioScores: [Double] = []
        for i in io.indices {
            var others = io
            others.remove(at: i)
            ioScores.append(try score(io[i], reference: others, spread: spread).score)
        }
        var nioScores: [Double] = []
        for sample in nio {
            nioScores.append(try score(sample, reference: io, spread: spread).score)
        }

        let ioMax = ioScores.max() ?? 1
        let threshold: Double
        if nioScores.isEmpty {
            threshold = ioMax * max(tolerance, 1.0)
        } else {
            threshold = bestThreshold(io: ioScores, nio: nioScores)
        }
        let correct = ioScores.filter { $0 <= threshold }.count + nioScores.filter { $0 > threshold }.count
        let quality = LearnQuality(correct: correct, total: ioScores.count + nioScores.count,
                                   ioMax: ioMax, nioMin: nioScores.min(), threshold: threshold)
        return Calibration(ioReference: io, spread: spread, threshold: threshold, quality: quality)
    }

    /// Schwelle mit den wenigsten Fehlern; bei gleicher Fehlerzahl die mit dem größten Abstand zu allen Werten.
    nonisolated private static func bestThreshold(io: [Double], nio: [Double]) -> Double {
        let all = (io + nio).sorted()
        var candidates: [Double] = []
        for k in 0..<(all.count - 1) {
            candidates.append((all[k] + all[k + 1]) / 2)
        }
        candidates.append((all.last ?? 1) * 1.05)

        var best = candidates[0]
        var bestErrors = Int.max
        var bestGap = -Double.infinity
        for c in candidates {
            let errors = io.filter { $0 > c }.count + nio.filter { $0 <= c }.count
            let gap = all.map { abs($0 - c) }.min() ?? 0
            if errors < bestErrors || (errors == bestErrors && gap > bestGap) {
                best = c
                bestErrors = errors
                bestGap = gap
            }
        }
        return best
    }

    nonisolated static func score(_ query: PrintSet, reference: [PrintSet], spread: [Double]) throws -> (score: Double, worst: Int) {
        var worstScore = 0.0
        var worst = 0
        for t in query.indices {
            var nearest = Double.infinity
            for ref in reference {
                let d = try distance(query[t], ref[t])
                nearest = min(nearest, d)
            }
            let normalized = nearest / spread[t]
            if normalized > worstScore {
                worstScore = normalized
                worst = t
            }
        }
        return (worstScore, worst)
    }

    nonisolated static func classify(_ query: PrintSet, calibration: Calibration) throws -> Classification {
        let (value, worst) = try score(query, reference: calibration.ioReference, spread: calibration.spread)
        let threshold = calibration.threshold
        let verdict: Verdict = value <= threshold ? .io : .nio
        let margin = abs(value - threshold) / max(threshold, 1e-6)
        let confidence = 0.5 + 0.5 * min(1, margin / 0.5)
        return Classification(verdict: verdict, confidence: confidence, score: value, threshold: threshold,
                              worstTile: worst == 0 ? nil : worst - 1)
    }

    nonisolated private static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) throws -> Double {
        var d = Float(0)
        try a.computeDistance(&d, to: b)
        return Double(d)
    }
}
