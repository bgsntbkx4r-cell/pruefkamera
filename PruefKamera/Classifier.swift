import Foundation
import UIKit
import Vision

/// Ein angelerntes Beispielbild (nur die Metadaten, für Liste und Speicherung).
struct SampleInfo: Codable, Identifiable, Hashable {
    let id: UUID
    let label: Verdict
    let created: Date
}

typealias LabeledPrint = (label: Verdict, print: VNFeaturePrintObservation)

/// Ergebnis der Klassifizierung.
struct Classification {
    let verdict: Verdict
    /// 0,5 … 1,0: wie eindeutig die Entscheidung ist.
    let confidence: Double
}

/// Erzeugt den Merkmalsvektor (Feature Print) eines Bildes mit Apples Vision-Framework.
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
}

/// Lernt iO/niO direkt am Gerät: Jedes angelernte Bild wird als Merkmalsvektor gespeichert.
/// Ein neues Bild bekommt die Klasse der ähnlichsten angelernten Bilder (k-nächste Nachbarn).
/// Sind nur iO-Bilder angelernt, gilt alles, was deutlich von ihnen abweicht, als niO.
@MainActor
final class Classifier: ObservableObject {
    @Published private(set) var samples: [SampleInfo] = []

    private var prints: [UUID: VNFeaturePrintObservation] = [:]
    private let directory = Storage.directory("Samples")
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    init() {
        load()
    }

    func count(_ label: Verdict) -> Int {
        samples.filter { $0.label == label }.count
    }

    func thumbnailURL(_ sample: SampleInfo) -> URL {
        directory.appendingPathComponent("\(sample.id.uuidString).jpg")
    }

    private func printURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).print")
    }

    func add(label: Verdict, print: VNFeaturePrintObservation, image: CGImage) throws {
        let info = SampleInfo(id: UUID(), label: label, created: Date())
        let data = try NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true)
        try data.write(to: printURL(info.id))
        if let jpeg = JPEG.data(from: image, maxSide: 240) {
            try? jpeg.write(to: thumbnailURL(info))
        }
        samples.append(info)
        prints[info.id] = print
        saveIndex()
    }

    func remove(_ sample: SampleInfo) {
        try? FileManager.default.removeItem(at: printURL(sample.id))
        try? FileManager.default.removeItem(at: thumbnailURL(sample))
        samples.removeAll { $0.id == sample.id }
        prints[sample.id] = nil
        saveIndex()
    }

    func removeAll() {
        for sample in samples {
            remove(sample)
        }
    }

    func snapshot() -> [LabeledPrint] {
        samples.compactMap { sample in
            prints[sample.id].map { (label: sample.label, print: $0) }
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
                let print = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: printData)
            else { continue }
            samples.append(sample)
            prints[sample.id] = print
        }
    }

    // MARK: Klassifizierung

    nonisolated static func classify(
        _ featurePrint: VNFeaturePrintObservation,
        samples: [LabeledPrint],
        tolerance: Double
    ) throws -> Classification {
        let ioPrints = samples.filter { $0.label == .io }.map { $0.print }
        let nioPrints = samples.filter { $0.label == .nio }.map { $0.print }

        let ioDistances = try ioPrints.map { try distance(featurePrint, $0) }
        let nioDistances = try nioPrints.map { try distance(featurePrint, $0) }

        // Fall 1: Beide Klassen angelernt → nächste Nachbarn vergleichen.
        if !ioDistances.isEmpty && !nioDistances.isEmpty {
            let dIO = nearestMean(ioDistances)
            let dNIO = nearestMean(nioDistances)
            let verdict: Verdict = dIO <= dNIO ? .io : .nio
            let sum = dIO + dNIO
            let confidence = sum > 0 ? max(dIO, dNIO) / sum : 0.5
            return Classification(verdict: verdict, confidence: confidence)
        }

        // Fall 2: Nur iO angelernt → Abweichung von den Gutteilen bewerten.
        guard ioPrints.count >= 2 else {
            throw AppError(message: "Bitte zuerst mindestens 2 iO-Teile anlernen (oder je 1 iO- und 1 niO-Teil).")
        }
        var nearest: [Double] = []
        for (i, a) in ioPrints.enumerated() {
            var best = Double.infinity
            for (j, b) in ioPrints.enumerated() where i != j {
                let dist = try distance(a, b)
                best = min(best, dist)
            }
            nearest.append(best)
        }
        let typicalSpread = nearest.reduce(0, +) / Double(nearest.count)
        let threshold = max(typicalSpread, 0.0001) * max(tolerance, 1.0)
        let d = ioDistances.min() ?? .infinity
        let ratio = d / threshold
        let verdict: Verdict = d <= threshold ? .io : .nio
        let confidence = verdict == .io ? max(0.5, 1 - ratio / 2) : min(1, max(0.5, ratio / 2))
        return Classification(verdict: verdict, confidence: confidence)
    }

    nonisolated private static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) throws -> Double {
        var d = Float(0)
        try a.computeDistance(&d, to: b)
        return Double(d)
    }

    /// Mittelwert der bis zu 3 kleinsten Abstände.
    nonisolated private static func nearestMean(_ distances: [Double]) -> Double {
        let nearest = distances.sorted().prefix(3)
        return nearest.reduce(0, +) / Double(nearest.count)
    }
}
