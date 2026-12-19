import CoreGraphics
import Foundation
import UIKit

/// Einstellungen des Prüfbereichs (ROI). Das Rechteck ist normiert (0…1), Ursprung oben links,
/// bezogen auf das Kamerabild im Hochformat.
struct ROIConfig: Codable, Equatable {
    var enabled = false
    var rect = CGRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)
    /// Position des Teils suchen und die ROI mitschieben.
    var tracking = true
    /// Suchbereich um die ROI, als Anteil der Bildbreite/-höhe in jede Richtung.
    var searchMargin = 0.15
    /// Unter diesem Übereinstimmungswert gilt das Teil als nicht gefunden.
    var minScore = 0.5
    /// Wonach die Position gesucht wird: Inhalt der ROI selbst oder ein eigenes Merkmal.
    var anchor: TrackingAnchor = .roi
    /// Rahmen um das Positions-Merkmal (normiert), nur bei `anchor == .feature`.
    var featureRect = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.15)
    /// Größte gesuchte Drehung in Grad (0 = nur Verschiebung).
    var maxRotation = 0.0

    init() {}

    // Eigene Dekodierung, damit gespeicherte Einstellungen älterer Versionen erhalten bleiben.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ROIConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        rect = try c.decodeIfPresent(CGRect.self, forKey: .rect) ?? d.rect
        tracking = try c.decodeIfPresent(Bool.self, forKey: .tracking) ?? d.tracking
        searchMargin = try c.decodeIfPresent(Double.self, forKey: .searchMargin) ?? d.searchMargin
        minScore = try c.decodeIfPresent(Double.self, forKey: .minScore) ?? d.minScore
        anchor = try c.decodeIfPresent(TrackingAnchor.self, forKey: .anchor) ?? d.anchor
        featureRect = try c.decodeIfPresent(CGRect.self, forKey: .featureRect) ?? d.featureRect
        maxRotation = try c.decodeIfPresent(Double.self, forKey: .maxRotation) ?? d.maxRotation
    }
}

/// Bezug der Positionsnachführung.
enum TrackingAnchor: String, Codable, CaseIterable, Identifiable {
    /// Der Inhalt der ROI wird wiedergefunden (bisheriges Verhalten).
    case roi
    /// Ein eigenes Merkmal wird gesucht, z. B. eine Kante oder Bohrung, die bei iO und niO gleich aussieht.
    /// Die ROI wandert um dieselbe Verschiebung mit.
    case feature

    var id: String { rawValue }
    var title: String { self == .roi ? "ROI-Inhalt" : "Merkmal" }
}

/// Speichert ROI-Einstellungen und das Referenzbild, auf dem die ROI festgelegt wurde.
@MainActor
final class ROIStore: ObservableObject {
    @Published var config: ROIConfig {
        didSet { saveConfig() }
    }
    @Published private(set) var reference: CGImage?

    private static let configKey = "roiConfig"
    private let directory = Storage.directory("ROI")
    var referenceURL: URL { directory.appendingPathComponent("reference.jpg") }
    /// Volles Kamerabild des zuletzt angelernten iO-Teils, für das Overlay im Live-Bild.
    var overlayURL: URL { directory.appendingPathComponent("overlay.jpg") }
    @Published private(set) var overlay: UIImage?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.configKey),
           let stored = try? JSONDecoder().decode(ROIConfig.self, from: data) {
            config = stored
        } else {
            config = ROIConfig()
        }
        reference = UIImage(contentsOfFile: referenceURL.path)?.cgImage
        overlay = UIImage(contentsOfFile: overlayURL.path)
    }

    /// Nach einem Programmwechsel neu laden.
    func reloadFromDisk() {
        Storage.ensure(directory)
        if let data = UserDefaults.standard.data(forKey: Self.configKey),
           let stored = try? JSONDecoder().decode(ROIConfig.self, from: data) {
            config = stored
        } else {
            config = ROIConfig()
        }
        reference = UIImage(contentsOfFile: referenceURL.path)?.cgImage
        overlay = UIImage(contentsOfFile: overlayURL.path)
    }

    func setOverlay(_ image: CGImage) {
        overlay = UIImage(cgImage: image)
        if let data = JPEG.data(from: image, maxSide: 1280, quality: 0.8) {
            try? data.write(to: overlayURL, options: .atomic)
        }
    }

    /// Bild für das Overlay: zuletzt angelerntes iO-Teil, sonst das ROI-Referenzbild.
    var overlayImage: UIImage? { overlay ?? reference.map { UIImage(cgImage: $0) } }

    func setReference(_ image: CGImage) {
        reference = image
        if let data = JPEG.data(from: image, quality: 0.9) {
            try? data.write(to: referenceURL, options: .atomic)
        }
    }

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configKey)
        }
    }
}

/// Ergebnis der ROI-Verarbeitung.
struct ROIResult {
    /// Zugeschnittenes Bild, das klassifiziert wird.
    let image: CGImage
    /// Tatsächlich verwendete ROI (normiert), nach der Nachführung.
    let rect: CGRect?
    /// Übereinstimmung mit dem Referenzbild (−1…1), nur bei Nachführung.
    let score: Double?
    /// false, wenn die Nachführung das Teil nicht sicher gefunden hat.
    let found: Bool
    /// Gefundene Lage des Positions-Merkmals (normiert), falls nach Merkmal nachgeführt wird.
    var feature: CGRect? = nil
    /// Drehung der ROI (und des Merkmals) um ihren Mittelpunkt, im Bogenmaß, im Uhrzeigersinn.
    var angle: Double = 0
}

enum ROIProcessor {
    static func apply(_ image: CGImage, config: ROIConfig, reference: CGImage?) -> ROIResult {
        guard config.enabled else {
            return ROIResult(image: image, rect: nil, score: nil, found: true)
        }

        var rect = clampToUnit(config.rect)
        var score: Double?
        var found = true
        var feature: CGRect?
        var angle = 0.0

        if config.tracking, let reference {
            // Gesucht wird entweder der ROI-Inhalt oder das eigene Merkmal; die ROI folgt Verschiebung und Drehung.
            let anchorRect = config.anchor == .feature ? clampToUnit(config.featureRect) : rect
            let maxAngle = max(0, min(180, config.maxRotation)) * .pi / 180
            if let match = TemplateMatcher.match(reference: reference, current: image,
                                                 roi: anchorRect, margin: config.searchMargin, maxAngle: maxAngle) {
                let W = Double(image.width), H = Double(image.height)
                // Rechnung in Pixeln: Punkt q der Referenz liegt jetzt bei c + R(θ)·(q + d − c).
                let c = CGPoint(x: anchorRect.midX * W, y: anchorRect.midY * H)
                let d = CGPoint(x: match.dx * W, y: match.dy * H)
                func moved(_ q: CGPoint) -> CGPoint {
                    let v = CGPoint(x: q.x + d.x - c.x, y: q.y + d.y - c.y)
                    let r = rotate(v, match.angle)
                    return CGPoint(x: (c.x + r.x) / W, y: (c.y + r.y) / H)
                }
                let roiCenter = moved(CGPoint(x: rect.midX * W, y: rect.midY * H))
                rect = clampToUnit(CGRect(x: roiCenter.x - rect.width / 2, y: roiCenter.y - rect.height / 2,
                                          width: rect.width, height: rect.height))
                if config.anchor == .feature {
                    let fc = moved(c)
                    feature = CGRect(x: fc.x - anchorRect.width / 2, y: fc.y - anchorRect.height / 2,
                                     width: anchorRect.width, height: anchorRect.height)
                }
                angle = match.angle
                score = match.score
                found = match.score >= config.minScore
            } else if config.anchor == .feature {
                // Merkmal ohne Struktur oder außerhalb des Bildes: Position unbekannt.
                score = nil
                found = false
            }
        }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let pixelRect = CGRect(x: rect.minX * width, y: rect.minY * height,
                               width: rect.width * width, height: rect.height * height).integral
        let cropped: CGImage
        if abs(angle) > 0.001 {
            cropped = cropRotated(image, rect: pixelRect, angle: angle) ?? image
        } else {
            cropped = image.cropping(to: pixelRect) ?? image
        }
        return ROIResult(image: cropped, rect: rect, score: score, found: found, feature: feature, angle: angle)
    }

    /// Dreht einen Vektor (Bildkoordinaten, y nach unten) um `angle` im Uhrzeigersinn.
    static func rotate(_ v: CGPoint, _ angle: Double) -> CGPoint {
        let cs = cos(angle), sn = sin(angle)
        return CGPoint(x: cs * v.x - sn * v.y, y: sn * v.x + cs * v.y)
    }

    /// Schneidet ein um seinen Mittelpunkt gedrehtes Rechteck aus und richtet es gerade aus.
    static func cropRotated(_ image: CGImage, rect: CGRect, angle: Double) -> CGImage? {
        let w = max(1, Int(rect.width)), h = max(1, Int(rect.height))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        // CoreGraphics zählt y von unten; dort entspricht eine Drehung im Uhrzeigersinn (y nach unten) rotate(+θ).
        let H = CGFloat(image.height)
        let centerBL = CGPoint(x: rect.midX, y: H - rect.midY)
        context.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        context.rotate(by: CGFloat(angle))
        context.translateBy(x: -centerBL.x, y: -centerBL.y)
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: H))
        return context.makeImage()
    }

    /// Hält das Rechteck innerhalb des Bildes, ohne seine Größe zu ändern (soweit möglich).
    static func clampToUnit(_ rect: CGRect) -> CGRect {
        let w = min(max(rect.width, 0.02), 1)
        let h = min(max(rect.height, 0.02), 1)
        let x = min(max(rect.minX, 0), 1 - w)
        let y = min(max(rect.minY, 0), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// Sucht den Inhalt der ROI des Referenzbildes im aktuellen Bild per normierter Kreuzkorrelation (NCC).
/// Gerechnet wird auf einem verkleinerten Graustufenbild, damit die Suche schnell bleibt.
enum TemplateMatcher {
    struct Match {
        /// Verschiebung im (zurückgedrehten) Bild, normiert auf Bildbreite/-höhe.
        let dx: Double
        let dy: Double
        /// −1…1, 1 = perfekte Übereinstimmung.
        let score: Double
        /// Gefundene Drehung im Bogenmaß, im Uhrzeigersinn.
        var angle: Double = 0
    }

    /// Zielgröße der Vorlage in Pixeln. Größer = genauer, aber langsamer.
    private static let templatePixels = 3000.0

    /// Sucht die Vorlage (Bereich `roi` im Referenzbild) im aktuellen Bild.
    /// Bei `maxAngle > 0` wird das aktuelle Bild probeweise um den Vorlagen-Mittelpunkt zurückgedreht,
    /// erst grob, dann fein um den besten Winkel.
    static func match(reference: CGImage, current: CGImage, roi: CGRect, margin: Double, maxAngle: Double = 0) -> Match? {
        let fullW = Double(current.width)
        let fullH = Double(current.height)
        let roiArea = roi.width * fullW * roi.height * fullH
        let scale = max(2.0, (roiArea / templatePixels).squareRoot())
        let w = max(16, Int(fullW / scale))
        let h = max(16, Int(fullH / scale))

        guard let ref = gray(reference, width: w, height: h) else { return nil }

        let tx = Int((roi.minX * Double(w)).rounded())
        let ty = Int((roi.minY * Double(h)).rounded())
        let tw = max(4, Int((roi.width * Double(w)).rounded()))
        let th = max(4, Int((roi.height * Double(h)).rounded()))
        guard tx >= 0, ty >= 0, tx + tw <= w, ty + th <= h else { return nil }

        // Vorlage mittelwertfrei machen.
        let n = tw * th
        var template = [Double](repeating: 0, count: n)
        var mean = 0.0
        for y in 0..<th {
            for x in 0..<tw {
                let v = Double(ref[(ty + y) * w + tx + x])
                template[y * tw + x] = v
                mean += v
            }
        }
        mean /= Double(n)
        var templateEnergy = 0.0
        for i in 0..<n {
            template[i] -= mean
            templateEnergy += template[i] * template[i]
        }
        // Eine einfarbige ROI hat keine Struktur, die man wiederfinden könnte.
        guard templateEnergy > 1e-6 else { return nil }

        let mx = max(1, Int(margin * Double(w)))
        let my = max(1, Int(margin * Double(h)))
        let center = CGPoint(x: Double(tx) + Double(tw) / 2, y: Double(ty) + Double(th) / 2)

        func search(_ angle: Double) -> Match? {
            let img: [UInt8]?
            if abs(angle) < 1e-6 {
                img = gray(current, width: w, height: h)
            } else {
                img = grayRotated(current, width: w, height: h, angle: angle, center: center)
            }
            guard let cur = img else { return nil }
            guard let r = ncc(cur, w: w, h: h, template: template, templateEnergy: templateEnergy,
                              tx: tx, ty: ty, tw: tw, th: th, mx: mx, my: my) else { return nil }
            return Match(dx: Double(r.dx) / Double(w), dy: Double(r.dy) / Double(h), score: r.score, angle: angle)
        }

        guard maxAngle > 1e-6 else { return search(0) }

        // Grob: Schrittweite 2 … 6 Grad, fein: 1 Grad um den besten Winkel.
        let deg = Double.pi / 180
        let coarse = min(6, max(2, maxAngle / deg / 8)) * deg
        var best: Match?
        var a = -maxAngle
        while a <= maxAngle + 1e-9 {
            if let m = search(a), m.score > (best?.score ?? -2) { best = m }
            a += coarse
        }
        if let b = best {
            var f = b.angle - coarse + deg
            while f < b.angle + coarse - 1e-9 {
                if abs(f - b.angle) > 1e-9, abs(f) <= maxAngle + 1e-9,
                   let m = search(f), m.score > (best?.score ?? -2) { best = m }
                f += deg
            }
        }
        return best
    }

    /// Normierte Kreuzkorrelation der Vorlage im Suchbereich (Verschiebung in Pixeln des kleinen Bildes).
    private static func ncc(_ cur: [UInt8], w: Int, h: Int, template: [Double], templateEnergy: Double,
                            tx: Int, ty: Int, tw: Int, th: Int, mx: Int, my: Int) -> (dx: Int, dy: Int, score: Double)? {
        let n = tw * th
        // Integralbilder für schnelle Fenstersummen.
        let iw = w + 1
        var sum = [Double](repeating: 0, count: iw * (h + 1))
        var sumSq = [Double](repeating: 0, count: iw * (h + 1))
        for y in 0..<h {
            var row = 0.0
            var rowSq = 0.0
            for x in 0..<w {
                let v = Double(cur[y * w + x])
                row += v
                rowSq += v * v
                sum[(y + 1) * iw + x + 1] = sum[y * iw + x + 1] + row
                sumSq[(y + 1) * iw + x + 1] = sumSq[y * iw + x + 1] + rowSq
            }
        }

        var bestScore = -2.0
        var bestDX = 0
        var bestDY = 0
        cur.withUnsafeBufferPointer { image in
            template.withUnsafeBufferPointer { tpl in
                for dy in -my...my {
                    let y0 = ty + dy
                    if y0 < 0 || y0 + th > h { continue }
                    for dx in -mx...mx {
                        let x0 = tx + dx
                        if x0 < 0 || x0 + tw > w { continue }

                        let a = y0 * iw + x0
                        let b = y0 * iw + x0 + tw
                        let c = (y0 + th) * iw + x0
                        let d = (y0 + th) * iw + x0 + tw
                        let s = sum[d] - sum[b] - sum[c] + sum[a]
                        let s2 = sumSq[d] - sumSq[b] - sumSq[c] + sumSq[a]
                        let windowEnergy = s2 - s * s / Double(n)
                        if windowEnergy <= 1e-6 { continue }

                        var cross = 0.0
                        for y in 0..<th {
                            let imageRow = (y0 + y) * w + x0
                            let templateRow = y * tw
                            for x in 0..<tw {
                                cross += Double(image[imageRow + x]) * tpl[templateRow + x]
                            }
                        }
                        let score = cross / (windowEnergy * templateEnergy).squareRoot()
                        if score > bestScore {
                            bestScore = score
                            bestDX = dx
                            bestDY = dy
                        }
                    }
                }
            }
        }
        guard bestScore > -2 else { return nil }
        return (bestDX, bestDY, bestScore)
    }

    /// Wie `gray`, aber um `center` (Pixel des kleinen Bildes, y nach unten) zurückgedreht:
    /// Ein Inhalt, der um `angle` im Uhrzeigersinn gedreht liegt, erscheint danach gerade.
    static func grayRotated(_ image: CGImage, width: Int, height: Int, angle: Double, center: CGPoint) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: width * height)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            // Puffer-Zeile 0 ist die oberste Bildzeile; CoreGraphics rechnet mit y von unten.
            let c = CGPoint(x: center.x, y: CGFloat(height) - center.y)
            context.translateBy(x: c.x, y: c.y)
            context.rotate(by: CGFloat(angle))
            context.translateBy(x: -c.x, y: -c.y)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }

    /// Zeichnet das Bild verkleinert in einen 8-Bit-Graustufenpuffer. Zeile 0 ist die oberste Bildzeile.
    static func gray(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: width * height)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }
}
