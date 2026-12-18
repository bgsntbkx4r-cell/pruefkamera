import Accelerate
import CoreGraphics
import CoreML
import CoreVideo
import Foundation

// „Anomalie fein“ nach dem PatchCore-Prinzip:
// Ein Bildnetz liefert für jede kleine Bildstelle einen Merkmalsvektor. Beim Anlernen werden die
// Stellen aller iO-Teile gesammelt. Bei der Prüfung ist der Wert jeder Stelle der Abstand zur
// ähnlichsten gesammelten Stelle. Die Karte dieser Werte ist die Heatmap, ihr Maximum der Abweichungswert.

/// Merkmale eines Bildes: grid × grid Stellen mit je `channels` Werten, zeilenweise.
public struct PatchFeatures {
    public let grid: Int
    public let channels: Int
    /// (grid · grid) × channels, Stelle für Stelle.
    public let data: [Float]

    public var count: Int { grid * grid }
}

/// Das Bildnetz (Core ML). Eingang: quadratisches RGB-Bild, Ausgang: 1 × C × (s/8) × (s/8).
public final class PatchNet: @unchecked Sendable {
    /// Wählbare Eingangsgrößen; die Merkmalskarte hat ein Achtel davon (28 … 100 Stellen je Seite).
    public static let sizes = [224, 320, 448, 640, 800]

    private let model: MLModel
    private let lock = NSLock()

    public init(compiledURL: URL, computeUnits: MLComputeUnits = .all) throws {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        model = try MLModel(contentsOf: compiledURL, configuration: config)
    }

    /// Wandelt ein .mlpackage in ein ladbares .mlmodelc um (für den Vergleichstest auf dem Mac).
    public static func compile(_ packageURL: URL) throws -> URL {
        try MLModel.compileModel(at: packageURL)
    }

    public static func grid(forSize size: Int) -> Int { size / 8 }

    public func features(_ image: CGImage, size: Int) throws -> PatchFeatures {
        let buffer = try Self.pixelBuffer(image, size: size)
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        lock.lock()
        defer { lock.unlock() }
        let output = try model.prediction(from: input)
        guard let array = output.featureValue(for: "features")?.multiArrayValue else {
            throw AppError(message: "Bildnetz lieferte keine Merkmale.")
        }
        let shape = array.shape.map { $0.intValue }
        guard shape.count == 4, shape[2] == shape[3] else {
            throw AppError(message: "Unerwartete Merkmalsform \(shape).")
        }
        let channels = shape[1]
        let grid = shape[2]
        // In ein zusammenhängendes Float-Feld C × (H·W) umwandeln, dann zu (H·W) × C drehen.
        let planar = MLShapedArray<Float>(converting: array).scalars
        var data = [Float](repeating: 0, count: planar.count)
        planar.withUnsafeBufferPointer { src in
            data.withUnsafeMutableBufferPointer { dst in
                vDSP_mtrans(src.baseAddress!, 1, dst.baseAddress!, 1, vDSP_Length(grid * grid), vDSP_Length(channels))
            }
        }
        return PatchFeatures(grid: grid, channels: channels, data: data)
    }

    /// Zeichnet das Bild (gestaucht) in einen quadratischen BGRA-Puffer.
    static func pixelBuffer(_ image: CGImage, size: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
                                      kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                                      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw AppError(message: "Bildpuffer konnte nicht angelegt werden.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw AppError(message: "Bildpuffer konnte nicht beschrieben werden.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return buffer
    }
}

/// Gesammelte iO-Stellen. Nach Herkunft sortiert, damit beim Kreuzvalidieren ein Teil ausgelassen werden kann.
public struct PatchBank {
    public let channels: Int
    public let count: Int
    let vectors: [Float]
    let norms: [Float]
    /// Für jedes Teil der Bereich seiner Stellen in `vectors`.
    let ranges: [Range<Int>]

    /// Höchstens `budget` Stellen; sind es mehr, wird je Teil gleichmäßig zufällig ausgedünnt.
    public init(_ samples: [PatchFeatures], budget: Int, seed: UInt64 = 42) {
        let channels = samples.first?.channels ?? 0
        let total = samples.reduce(0) { $0 + $1.count }
        let perSample = total <= budget ? Int.max : max(1, budget / max(samples.count, 1))
        var rng = SplitMix(seed: seed)
        var vectors: [Float] = []
        vectors.reserveCapacity(min(total, budget) * channels)
        var ranges: [Range<Int>] = []
        for sample in samples {
            let start = vectors.count / max(channels, 1)
            var indices = Array(0..<sample.count)
            if indices.count > perSample {
                for i in 0..<perSample {
                    let j = i + Int(rng.next() % UInt64(indices.count - i))
                    indices.swapAt(i, j)
                }
                indices = Array(indices[0..<perSample]).sorted()
            }
            for p in indices {
                vectors.append(contentsOf: sample.data[(p * channels)..<((p + 1) * channels)])
            }
            ranges.append(start..<(vectors.count / max(channels, 1)))
        }
        self.channels = channels
        self.count = vectors.count / max(channels, 1)
        self.vectors = vectors
        self.norms = PatchEngine.squaredNorms(vectors, channels: channels)
        self.ranges = ranges
    }
}

/// Ergebnis des Anlernens für „Anomalie fein“.
public struct PatchCalibration {
    public let bank: PatchBank
    public let threshold: Double
    public let quality: LearnQuality
    public let size: Int
    /// Typischer Abweichungswert einer iO-Stelle (Median), Nullpunkt der Heatmap.
    public var baseline: Double = 0
    public var grid: Int { PatchNet.grid(forSize: size) }
}

public enum PatchEngine {
    /// Standard-Obergrenze der gesammelten Stellen (Speicher und Prüfzeit).
    public static let defaultBudget = 60_000

    static func squaredNorms(_ v: [Float], channels: Int) -> [Float] {
        guard channels > 0 else { return [] }
        let n = v.count / channels
        var norms = [Float](repeating: 0, count: n)
        v.withUnsafeBufferPointer { p in
            for i in 0..<n {
                var s: Float = 0
                vDSP_svesq(p.baseAddress! + i * channels, 1, &s, vDSP_Length(channels))
                norms[i] = s
            }
        }
        return norms
    }

    /// Abstand jeder Stelle zur ähnlichsten Stelle der Bank, optional ohne die Stellen eines Teils.
    public static func nearest(_ query: PatchFeatures, bank: PatchBank, excluding excluded: Int? = nil) -> [Float] {
        let c = bank.channels
        let p = query.count
        let n = bank.count
        var best = [Float](repeating: .greatestFiniteMagnitude, count: p)
        guard n > 0, c == query.channels else { return best }
        let skip = excluded.map { bank.ranges[$0] } ?? 0..<0
        let qNorms = squaredNorms(query.data, channels: c)

        let qChunk = 512
        let bChunk = 4096
        var dots = [Float](repeating: 0, count: qChunk * bChunk)
        var row = [Float](repeating: 0, count: bChunk)
        query.data.withUnsafeBufferPointer { q in
            bank.vectors.withUnsafeBufferPointer { b in
                bank.norms.withUnsafeBufferPointer { bn in
                    var q0 = 0
                    while q0 < p {
                        let qs = min(qChunk, p - q0)
                        var b0 = 0
                        while b0 < n {
                            let bs = min(bChunk, n - b0)
                            // dots[qs × bs] = Q · Bᵀ
                            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                                        Int32(qs), Int32(bs), Int32(c), 1,
                                        q.baseAddress! + q0 * c, Int32(c),
                                        b.baseAddress! + b0 * c, Int32(c),
                                        0, &dots, Int32(bs))
                            // Bereiche dieses Blocks, die nicht ausgelassen werden.
                            let block = b0..<(b0 + bs)
                            var parts: [Range<Int>] = []
                            if skip.isEmpty || !block.overlaps(skip) {
                                parts = [block]
                            } else {
                                if block.lowerBound < skip.lowerBound { parts.append(block.lowerBound..<skip.lowerBound) }
                                if skip.upperBound < block.upperBound { parts.append(skip.upperBound..<block.upperBound) }
                            }
                            for i in 0..<qs {
                                // |b|² − 2·q·b; |q|² kommt am Ende dazu.
                                var minus2: Float = -2
                                dots.withUnsafeBufferPointer { d in
                                    vDSP_vsma(d.baseAddress! + i * bs, 1, &minus2, bn.baseAddress! + b0, 1, &row, 1, vDSP_Length(bs))
                                }
                                for part in parts {
                                    var m: Float = 0
                                    row.withUnsafeBufferPointer { r in
                                        vDSP_minv(r.baseAddress! + (part.lowerBound - b0), 1, &m, vDSP_Length(part.count))
                                    }
                                    if m < best[q0 + i] { best[q0 + i] = m }
                                }
                            }
                            b0 += bs
                        }
                        q0 += qs
                    }
                }
            }
        }
        for i in 0..<p {
            best[i] = (max(0, best[i] + qNorms[i])).squareRoot()
        }
        return best
    }

    /// Weichzeichnen auf dem Raster (3 × 3 Gauß, bei feinem Raster mehrfach), gegen Einzelausreißer.
    public static func smooth(_ map: [Float], grid: Int) -> [Float] {
        var current = map
        let passes = max(1, grid / 40)
        let w: [Float] = [1, 2, 1]
        for _ in 0..<passes {
            var out = [Float](repeating: 0, count: current.count)
            for y in 0..<grid {
                for x in 0..<grid {
                    var sum: Float = 0
                    var weight: Float = 0
                    for dy in -1...1 {
                        let yy = min(max(y + dy, 0), grid - 1)
                        for dx in -1...1 {
                            let xx = min(max(x + dx, 0), grid - 1)
                            let k = w[dy + 1] * w[dx + 1]
                            sum += current[yy * grid + xx] * k
                            weight += k
                        }
                    }
                    out[y * grid + x] = sum / weight
                }
            }
            current = out
        }
        return current
    }

    /// Abweichungskarte (geglättet) und deren Maximum mit Position.
    public static func scoreMap(_ query: PatchFeatures, bank: PatchBank, excluding: Int? = nil) -> (score: Double, map: [Float], worst: Int) {
        let map = smooth(nearest(query, bank: bank, excluding: excluding), grid: query.grid)
        var worst = 0
        for i in map.indices where map[i] > map[worst] { worst = i }
        return (Double(map.isEmpty ? 0 : map[worst]), map, worst)
    }

    /// Größte zusammenhängende Fläche (4er-Nachbarschaft) von Stellen über `threshold`, in Stellen.
    public static func largestBlob(_ map: [Float], grid: Int, threshold: Float) -> Int {
        var seen = [Bool](repeating: false, count: map.count)
        var best = 0
        var stack: [Int] = []
        for start in map.indices where map[start] > threshold && !seen[start] {
            seen[start] = true
            stack.append(start)
            var size = 0
            while let i = stack.popLast() {
                size += 1
                let x = i % grid, y = i / grid
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                    where nx >= 0 && ny >= 0 && nx < grid && ny < grid {
                    let j = ny * grid + nx
                    if !seen[j] && map[j] > threshold {
                        seen[j] = true
                        stack.append(j)
                    }
                }
            }
            best = max(best, size)
        }
        return best
    }

    /// Quantil (0…1) einer Werteliste.
    public static func quantile(_ values: [Float], _ q: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let k = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * q).rounded())))
        return sorted[k]
    }

    /// Abweichungskarten aller iO-Teile per Kreuzvalidierung (jedes ohne seine eigenen Stellen).
    public static func looMaps(_ io: [PatchFeatures], bank: PatchBank) -> [[Float]] {
        var maps = [[Float]](repeating: [], count: io.count)
        maps.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: io.count) { i in
                out[i] = scoreMap(io[i], bank: bank, excluding: i).map
            }
        }
        return maps
    }

    /// Abweichungskarten beliebiger Bilder gegen die ganze Bank.
    public static func maps(_ queries: [PatchFeatures], bank: PatchBank) -> [[Float]] {
        var maps = [[Float]](repeating: [], count: queries.count)
        maps.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: queries.count) { i in
                out[i] = scoreMap(queries[i], bank: bank).map
            }
        }
        return maps
    }

    public static func calibrate(io: [PatchFeatures], nio: [PatchFeatures], tolerance: Double, size: Int,
                                 budget: Int = defaultBudget) throws -> PatchCalibration {
        guard io.count >= 2 else {
            throw AppError(message: "Mindestens 2 iO-Teile anlernen, besser 10 oder mehr.")
        }
        let bank = PatchBank(io, budget: budget)
        // Kreuzvalidierung: jedes iO-Teil ohne seine eigenen Stellen, jedes niO-Teil gegen alle.
        var ioScores = [Double](repeating: 0, count: io.count)
        var ioMedians = [Double](repeating: 0, count: io.count)
        ioScores.withUnsafeMutableBufferPointer { out in
            ioMedians.withUnsafeMutableBufferPointer { med in
                DispatchQueue.concurrentPerform(iterations: io.count) { i in
                    let r = scoreMap(io[i], bank: bank, excluding: i)
                    out[i] = r.score
                    let sorted = r.map.sorted()
                    med[i] = sorted.isEmpty ? 0 : Double(sorted[sorted.count / 2])
                }
            }
        }
        var nioScores = [Double](repeating: 0, count: nio.count)
        nioScores.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: nio.count) { i in
                out[i] = scoreMap(nio[i], bank: bank).score
            }
        }
        let ioMax = ioScores.max() ?? 1
        let threshold = nioScores.isEmpty
            ? ioMax * max(tolerance, 1.0)
            : AnomalyEngine.bestThreshold(io: ioScores, nio: nioScores)
        let correct = ioScores.filter { $0 <= threshold }.count + nioScores.filter { $0 > threshold }.count
        let quality = LearnQuality(correct: correct, total: ioScores.count + nioScores.count,
                                   ioMax: ioMax, nioMin: nioScores.min(), threshold: threshold)
        let baseline = ioMedians.sorted()[ioMedians.count / 2]
        return PatchCalibration(bank: bank, threshold: threshold, quality: quality, size: size,
                                baseline: min(baseline, threshold * 0.8))
    }

    public static func classify(_ query: PatchFeatures, calibration: PatchCalibration) -> Classification {
        let (value, map, worst) = scoreMap(query, bank: calibration.bank)
        let threshold = calibration.threshold
        let verdict: Verdict = value <= threshold ? .io : .nio
        let margin = abs(value - threshold) / max(threshold, 1e-6)
        let confidence = 0.5 + 0.5 * min(1, margin / 0.5)
        // Heatmap: typische iO-Stelle = 0 (tiefblau), Schwelle = 1. So hebt sich eine Abweichung
        // deutlich vom Hintergrund ab, auch wenn die Schwelle hoch liegt.
        let base = calibration.baseline
        let span = max(threshold - base, 1e-6)
        let ratios = map.map { max(0, (Double($0) - base) / span) }
        let g = Double(query.grid)
        let point = CGPoint(x: (Double(worst % query.grid) + 0.5) / g, y: (Double(worst / query.grid) + 0.5) / g)
        return Classification(verdict: verdict, confidence: confidence, score: value, threshold: threshold,
                              worstTile: nil, tileRatios: ratios, worstPoint: point)
    }
}

/// Kleiner, reproduzierbarer Zufallsgenerator.
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
