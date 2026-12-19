import SwiftUI

/// Zeichnet die ROI über ein Bild mit bekanntem Seitenverhältnis (aspect-fit).
/// Im Bearbeitungsmodus lässt sie sich verschieben (Rahmen ziehen) und in der Größe ändern (runder Griff).
struct ROIOverlay: View {
    @Binding var rect: CGRect
    var color: Color
    var editable: Bool
    /// Breite / Höhe des angezeigten Bildes.
    var aspect: CGFloat = CameraModel.frameAspect
    /// Drehung um den Mittelpunkt (Bogenmaß, im Uhrzeigersinn), nur zur Anzeige.
    var angle: Double = 0

    @State private var dragStart: CGRect?

    var body: some View {
        GeometryReader { geo in
            let frame = Self.fitted(geo.size, aspect: aspect)
            let r = CGRect(x: frame.minX + rect.minX * frame.width,
                           y: frame.minY + rect.minY * frame.height,
                           width: rect.width * frame.width,
                           height: rect.height * frame.height)
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(editable ? 0.08 : 0))
                    .overlay(
                        Rectangle().stroke(color, style: StrokeStyle(lineWidth: 3, dash: editable ? [10, 5] : []))
                    )
                    .frame(width: r.width, height: r.height)
                    .rotationEffect(.radians(angle))
                    .position(x: r.midX, y: r.midY)
                    .gesture(moveGesture(frame))

                if editable {
                    Circle()
                        .fill(color)
                        .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.white))
                        .frame(width: 30, height: 30)
                        .position(x: r.maxX, y: r.maxY)
                        .gesture(resizeGesture(frame))
                }
            }
        }
        .allowsHitTesting(editable)
    }

    private func moveGesture(_ frame: CGRect) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStart == nil { dragStart = rect }
                guard let start = dragStart, frame.width > 0, frame.height > 0 else { return }
                rect = ROIProcessor.clampToUnit(start.offsetBy(dx: value.translation.width / frame.width,
                                                               dy: value.translation.height / frame.height))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture(_ frame: CGRect) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStart == nil { dragStart = rect }
                guard let start = dragStart, frame.width > 0, frame.height > 0 else { return }
                let width = min(max(start.width + value.translation.width / frame.width, 0.05), 1 - start.minX)
                let height = min(max(start.height + value.translation.height / frame.height, 0.05), 1 - start.minY)
                rect = CGRect(x: start.minX, y: start.minY, width: width, height: height)
            }
            .onEnded { _ in dragStart = nil }
    }

    /// Rechteck, das ein Bild mit diesem Seitenverhältnis bei aspect-fit in `size` einnimmt.
    static func fitted(_ size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        if size.width / size.height > aspect {
            let w = size.height * aspect
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
        } else {
            let h = size.width / aspect
            return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
        }
    }
}

/// Untere Leiste im Modus „ROI“.
struct ROIPanel: View {
    @EnvironmentObject private var roi: ROIStore
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SetupLockBanner()
            Group {
            Toggle("ROI verwenden", isOn: $roi.config.enabled)

            if roi.config.enabled {
                Toggle("Position nachführen", isOn: $roi.config.tracking)

                if roi.config.tracking {
                    Picker("Nachführen nach", selection: $roi.config.anchor) {
                        ForEach(TrackingAnchor.allCases) { anchor in
                            Text(anchor.title).tag(anchor)
                        }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Suchbereich ± \(Int(roi.config.searchMargin * 100)) % · Mindest-Übereinstimmung \(Int(roi.config.minScore * 100)) %")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Slider(value: $roi.config.searchMargin, in: 0.02...0.4, step: 0.01)
                            Slider(value: $roi.config.minScore, in: 0.2...0.95, step: 0.05)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(roi.config.maxRotation > 0
                             ? "Drehung suchen ± \(Int(roi.config.maxRotation))°"
                             : "Drehung suchen: aus (nur Verschiebung)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $roi.config.maxRotation, in: 0...180, step: 5)
                    }
                }

                Button {
                    Task { await model.captureReference() }
                } label: {
                    Label(roi.reference == nil ? "Referenzbild aufnehmen" : "Referenzbild neu aufnehmen",
                          systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy)

                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            }
            .disabled(model.isSetupLocked)

            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if let info = model.info {
                Text(info).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var hint: String {
        var text = "Leg ein Teil in Normallage, zieh den gelben Rahmen um den Prüfbereich und nimm das Referenzbild auf."
        if roi.config.tracking && roi.config.anchor == .feature {
            text += " Zieh den blauen Rahmen um ein Merkmal, das bei iO und niO gleich aussieht, z. B. eine Kante, Bohrung oder Beschriftung. Die App sucht bei jeder Prüfung dieses Merkmal und schiebt die ROI um dieselbe Strecke mit. Das Referenzbild darf dann auch ein niO-Teil sein."
        } else if roi.config.tracking {
            text += " Die App sucht den Inhalt der ROI dann bei jeder Prüfung im Suchbereich und schiebt den Rahmen mit. Dafür sollte das Referenzbild ein iO-Teil sein."
        }
        if roi.config.tracking && roi.config.maxRotation > 0 {
            text += " Mit „Drehung suchen“ findet die App auch gedrehte Teile, dreht die ROI mit und richtet das Prüfbild gerade aus. Ein großer Winkelbereich kostet Prüfzeit."
        }
        if !classifier.samples.isEmpty {
            text += " Nach einer Änderung der ROI bitte die Teile neu anlernen."
        }
        return text
    }
}
