import SwiftUI
import UIKit

/// Farbige Hot/Cold-Heatmap der Abweichung je Rasterfeld, weich überblendet.
/// Blau = wie die angelernten Teile, Gelb = nahe der Schwelle, Rot = deutlich darüber.
struct HeatmapOverlay: View {
    /// Abweichung je Feld relativ zur Schwelle (1 = genau auf der Schwelle), zeilenweise.
    let ratios: [Double]
    /// Bereich im Bild (normiert), über den die Heatmap gelegt wird: ROI oder ganzes Bild.
    let region: CGRect
    var aspect: CGFloat = CameraModel.frameAspect
    var opacity: Double = 0.5
    /// Drehung der ROI (Bogenmaß, im Uhrzeigersinn).
    var angle: Double = 0

    var body: some View {
        GeometryReader { geo in
            let frame = ROIOverlay.fitted(geo.size, aspect: aspect)
            let r = CGRect(x: frame.minX + region.minX * frame.width,
                           y: frame.minY + region.minY * frame.height,
                           width: region.width * frame.width,
                           height: region.height * frame.height)
            if let image = Self.image(ratios) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: r.width, height: r.height)
                    .rotationEffect(.radians(angle))
                    .position(x: r.midX, y: r.midY)
                    .opacity(opacity)
                    .blendMode(.normal)
            }
        }
        .allowsHitTesting(false)
    }

    /// Kleines Bild mit einem Pixel je Feld, plus Randpixel, damit die Überblendung bis an den Rand reicht.
    static func image(_ ratios: [Double]) -> CGImage? {
        let grid = Int(Double(ratios.count).squareRoot().rounded())
        guard grid > 0, grid * grid == ratios.count else { return nil }
        let size = grid
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for row in 0..<grid {
            for col in 0..<grid {
                let (r, g, b) = color(ratios[row * grid + col])
                let i = (row * size + col) * 4
                pixels[i] = r
                pixels[i + 1] = g
                pixels[i + 2] = b
                pixels[i + 3] = 255
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Farbskala „Jet“: 0 → Blau, 0,25 → Cyan, 0,5 → Grün, 0,75 → Gelb, 1 → Rot.
    /// Die Schwelle (ratio 1) liegt bei Gelb-Orange, ab 1,5 × Schwelle ist es tiefrot.
    static func color(_ ratio: Double) -> (UInt8, UInt8, UInt8) {
        let v = min(max(ratio / 1.5, 0), 1)
        func clamp(_ x: Double) -> UInt8 { UInt8(min(max(x, 0), 1) * 255) }
        let r = clamp(1.5 - abs(4 * v - 3))
        let g = clamp(1.5 - abs(4 * v - 2))
        let b = clamp(1.5 - abs(4 * v - 1))
        return (r, g, b)
    }
}

/// Kleiner runder Schalter für die Bildecke.
/// Runder Knopf zum Ein- und Ausblenden des Referenzbilds (wie der Heatmap-Knopf).
struct OverlayToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Image(systemName: isOn ? "square.2.layers.3d.fill" : "square.2.layers.3d")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn ? .cyan : .white)
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(isOn ? "Referenzbild ausblenden" : "Referenzbild einblenden")
        .padding(8)
    }
}

struct HeatmapToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Image(systemName: isOn ? "flame.fill" : "flame")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn ? .orange : .white)
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(isOn ? "Heatmap ausblenden" : "Heatmap einblenden")
        .padding(8)
    }
}
