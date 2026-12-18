// Prüf-Logik ohne UI-Abhängigkeiten. Diese Datei wird sowohl in die iPhone-App
// als auch in das Benchmark-Programm (macOS, Swift Package „PruefCore“) kompiliert,
// damit der Vergleichstest exakt denselben Code prüft wie die App.

import CoreGraphics
import CoreML
import CreateML
import Foundation
import Vision

/// Ergebnis einer Prüfung.
public enum Verdict: String, Codable, Hashable, CaseIterable {
    case io = "iO"
    case nio = "niO"
}

/// Fehler mit verständlicher Meldung für die Anzeige.
public struct AppError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Merkmalsvektoren eines Bildes: Index 0 = ganze ROI, danach die Rasterfelder zeilenweise.
public typealias PrintSet = [VNFeaturePrintObservation]

/// Ergebnis der Klassifizierung.
public struct Classification {
    public let verdict: Verdict
    /// 0,5 … 1,0: bei „Anomalie“ der Abstand zur Schwelle, bei „Klassifizierung“ die Modellwahrscheinlichkeit.
    public let confidence: Double
    /// Anomalie: Abweichungswert des auffälligsten Feldes (1 ≈ typische iO-Streuung).
    /// Klassifizierung: Wahrscheinlichkeit für niO.
    public let score: Double
    public let threshold: Double
    /// Auffälligstes Rasterfeld (0 … grid²−1), nil wenn die ganze ROI am auffälligsten war.
    public let worstTile: Int?
    /// Abweichung je Rasterfeld (zeilenweise), geteilt durch die Schwelle: 1 = genau auf der Schwelle.
    /// Grundlage der Heatmap; nil, wenn nicht berechnet.
    public var tileRatios: [Double]? = nil
    /// „Anomalie fein“: auffälligste Stelle, normiert innerhalb der ROI (0…1).
    public var worstPoint: CGPoint? = nil
    /// „Anomalie fein“ mit Flächen-Regel: größte zusammenhängende auffällige Fläche (Anteil der ROI).
    public var area: Double? = nil
}

/// Wie gut sich die angelernten Teile trennen lassen (Kreuzvalidierung).
public struct LearnQuality {
    public let correct: Int
    public let total: Int
    public let ioMax: Double
    public let nioMin: Double?
    public let threshold: Double

    public var separated: Bool { nioMin.map { $0 > ioMax } ?? true }
}

/// Aus den angelernten Teilen berechnete Grundlage für die Anomalie-Prüfung.
public struct Calibration {
    public let ioReference: [PrintSet]
    /// Typische Streuung der iO-Teile je Feld, zum Normieren der Abstände.
    public let spread: [Double]
    public let threshold: Double
    public let quality: LearnQuality
}

/// Erzeugt Merkmalsvektoren (Feature Prints) mit Apples Vision-Framework.
public enum FeaturePrinter {
    public static func make(_ image: CGImage) throws -> VNFeaturePrintObservation {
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
    public static func makeSet(_ image: CGImage, grid: Int = AnomalyEngine.grid) throws -> PrintSet {
        var prints = [try make(image)]
        guard grid > 1 else { return prints }
        let w = image.width
        let h = image.height
        for row in 0..<grid {
            for col in 0..<grid {
                // Ganzzahlige Pixelgrenzen, die exakt im Bild liegen.
                let x0 = col * w / grid, x1 = (col + 1) * w / grid
                let y0 = row * h / grid, y1 = (row + 1) * h / grid
                let rect = CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
                guard let tile = copyRegion(of: image, rect: rect) else {
                    throw AppError(message: "Bildfeld konnte nicht ausgeschnitten werden.")
                }
                prints.append(try make(tile))
            }
        }
        return prints
    }

    /// Schneidet einen Bereich aus und zeichnet ihn in einen eigenen, zusammenhängenden RGBA-Puffer.
    /// (Ein bloßer Ausschnitt mit cropping(to:) teilt sich den Speicher mit dem Original.)
    public static func copyRegion(of image: CGImage, rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let r = rect.integral.intersection(bounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        let width = Int(r.width)
        let height = Int(r.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // CoreGraphics zählt y von unten: das Bild so verschieben, dass r in den Puffer fällt.
        let drawRect = CGRect(x: -r.minX, y: r.maxY - CGFloat(image.height), width: CGFloat(image.width), height: CGFloat(image.height))
        context.draw(image, in: drawRect)
        return context.makeImage()
    }
}

/// Anomalie-Erkennung: Jedes Feld des Prüfbildes wird mit demselben Feld aller iO-Teile verglichen
/// und auf die typische iO-Streuung normiert. Das auffälligste Feld bestimmt den Abweichungswert.
public enum AnomalyEngine {
    /// Raster der Felder (3 → 3 × 3).
    public static let grid = 3

    public static func tileRect(row: Int, col: Int, grid: Int, in base: CGRect) -> CGRect {
        let w = base.width / CGFloat(grid)
        let h = base.height / CGFloat(grid)
        return CGRect(x: base.minX + CGFloat(col) * w, y: base.minY + CGFloat(row) * h, width: w, height: h)
    }

    /// Typische Streuung je Feld: mittlerer Abstand jedes iO-Teils zu seinem nächsten iO-Nachbarn.
    public static func spread(io: [PrintSet]) throws -> [Double] {
        let fields = io[0].count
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
        return spread
    }

    public static func calibrate(io: [PrintSet], nio: [PrintSet], tolerance: Double) throws -> Calibration {
        guard io.count >= 2 else {
            throw AppError(message: "Mindestens 2 iO-Teile anlernen, besser 10 oder mehr.")
        }
        let spread = try spread(io: io)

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
    static func bestThreshold(io: [Double], nio: [Double]) -> Double {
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

    public static func score(_ query: PrintSet, reference: [PrintSet], spread: [Double]) throws -> (score: Double, worst: Int) {
        let detail = try scoreDetail(query, reference: reference, spread: spread)
        return (detail.score, detail.worst)
    }

    /// Wie score, liefert zusätzlich den normierten Abweichungswert jedes Feldes (Index 0 = ganze ROI).
    public static func scoreDetail(_ query: PrintSet, reference: [PrintSet], spread: [Double]) throws -> (score: Double, worst: Int, fields: [Double]) {
        var worstScore = 0.0
        var worst = 0
        var fields: [Double] = []
        for t in query.indices {
            var nearest = Double.infinity
            for ref in reference {
                let d = try distance(query[t], ref[t])
                nearest = min(nearest, d)
            }
            let normalized = nearest / spread[t]
            fields.append(normalized)
            if normalized > worstScore {
                worstScore = normalized
                worst = t
            }
        }
        return (worstScore, worst, fields)
    }

    public static func classify(_ query: PrintSet, calibration: Calibration) throws -> Classification {
        let (value, worst, fields) = try scoreDetail(query, reference: calibration.ioReference, spread: calibration.spread)
        let threshold = calibration.threshold
        let verdict: Verdict = value <= threshold ? .io : .nio
        let margin = abs(value - threshold) / max(threshold, 1e-6)
        let confidence = 0.5 + 0.5 * min(1, margin / 0.5)
        let ratios = fields.dropFirst().map { $0 / max(threshold, 1e-6) }
        return Classification(verdict: verdict, confidence: confidence, score: value, threshold: threshold,
                              worstTile: worst == 0 ? nil : worst - 1, tileRatios: Array(ratios))
    }

    static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) throws -> Double {
        var d = Float(0)
        try a.computeDistance(&d, to: b)
        return Double(d)
    }
}

/// Trainierte Klassifizierung mit Create ML: festes Bildmodell (Scene Print), darauf eine logistische Regression.
public enum ClassifierEngine {
    public struct Trained {
        public let model: VNCoreMLModel
        public let trainingAccuracy: Double?
        public let validationAccuracy: Double?
        /// Ort des kompilierten Modells (.mlmodelc), temporär.
        public let compiledURL: URL
    }

    /// files: Bild-URLs je Klasse („iO“, „niO“). rawURL: wohin die .mlmodel-Datei geschrieben wird.
    public static func train(files: [String: [URL]],
                             augmentation: MLImageClassifier.ImageAugmentationOptions,
                             rawURL: URL) async throws -> Trained {
        let parameters = MLImageClassifier.ModelParameters(
            validation: .split(strategy: .automatic),
            maxIterations: 50,
            augmentation: augmentation,
            algorithm: .transferLearning(featureExtractor: .scenePrint(revision: 2), classifier: .logisticRegressor)
        )
        let classifier = try MLImageClassifier(trainingData: .filesByLabel(files), parameters: parameters)

        try? FileManager.default.removeItem(at: rawURL)
        try classifier.write(to: rawURL, metadata: nil)
        let compiled = try await MLModel.compileModel(at: rawURL)
        let model = try VNCoreMLModel(for: MLModel(contentsOf: compiled))

        let training = classifier.trainingMetrics
        let validation = classifier.validationMetrics
        return Trained(
            model: model,
            trainingAccuracy: training.isValid ? 1 - training.classificationError : nil,
            validationAccuracy: validation.isValid ? 1 - validation.classificationError : nil,
            compiledURL: compiled
        )
    }

    public static func classify(_ image: CGImage, model: VNCoreMLModel) throws -> Classification {
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard
            let observations = request.results as? [VNClassificationObservation],
            let top = observations.max(by: { $0.confidence < $1.confidence }),
            let verdict = Verdict(rawValue: top.identifier)
        else {
            throw AppError(message: "Das Modell hat kein Ergebnis geliefert.")
        }
        let nioProbability = Double(observations.first { $0.identifier == Verdict.nio.rawValue }?.confidence ?? 0)
        return Classification(verdict: verdict, confidence: Double(top.confidence),
                              score: nioProbability, threshold: 0.5, worstTile: nil)
    }
}
