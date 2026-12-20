import SwiftUI

extension AppModel {
    /// Kamera und ROI sind gesperrt, sobald Teile angelernt sind (bis der Bediener ausdrücklich entsperrt).
    var isSetupLocked: Bool { !classifier.samples.isEmpty && !setupUnlocked }
}

/// Kamera-Einstellungen direkt unter dem Live-Bild (Modus „Anlernen“), mit Sperre nach dem Anlernen.
struct CameraControls: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier

    @AppStorage(AppSettings.Key.camera) private var cameraRaw = CameraChoice.wide.rawValue
    @AppStorage(AppSettings.Key.zoom) private var zoom = 1.0
    @AppStorage(AppSettings.Key.manualFocus) private var manualFocus = false
    @AppStorage(AppSettings.Key.lensPosition) private var lensPosition = 0.5
    @AppStorage(AppSettings.Key.torchOn) private var torchOn = false
    @AppStorage(AppSettings.Key.torchLevel) private var torchLevel = 0.5

    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                SetupLockBanner()
                Group {
                    Picker("Objektiv", selection: $cameraRaw) {
                        ForEach(CameraChoice.available()) { Text($0.title).tag($0.rawValue) }
                    }
                    HStack {
                        Text("Zoom \(zoom, specifier: "%.1f")×").font(.callout).frame(width: 90, alignment: .leading)
                        Slider(value: $zoom, in: 1...5, step: 0.1)
                    }
                    Toggle("Fokus manuell", isOn: $manualFocus).font(.callout)
                    if manualFocus {
                        HStack {
                            Text("nah").font(.caption)
                            Slider(value: $lensPosition, in: 0...1, step: 0.01)
                            Text("fern").font(.caption)
                        }
                    }
                    Toggle("iPhone-Licht", isOn: $torchOn).font(.callout)
                    if torchOn {
                        HStack {
                            Text("Helligkeit \(Int(torchLevel * 100)) %").font(.callout).frame(width: 120, alignment: .leading)
                            Slider(value: $torchLevel, in: 0.05...1.0, step: 0.05)
                        }
                    }
                }
                .disabled(model.isSetupLocked)
                // Fixieren ändert die Einrichtung nicht und bleibt deshalb auch im gesperrten Zustand möglich.
                // Freigeben ist gesperrt, solange die Einrichtung gesperrt ist.
                Button {
                    camera.setLocked(!camera.isLocked)
                } label: {
                    Label(camera.isLocked ? "Belichtung und Fokus freigeben" : "Belichtung und Fokus fixieren",
                          systemImage: camera.isLocked ? "lock.open" : "lock")
                }
                .font(.callout)
                .disabled(model.isSetupLocked && camera.isLocked)
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.isSetupLocked ? "lock.fill" : "camera")
                Text("Kamera einstellen").font(.callout)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .onChange(of: cameraRaw) { _, _ in camera.selectCamera(AppSettings.camera) }
        .onChange(of: zoom) { _, _ in camera.applyLens() }
        .onChange(of: manualFocus) { _, _ in camera.applyLens() }
        .onChange(of: lensPosition) { _, _ in camera.applyLens() }
        .onChange(of: torchOn) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
        .onChange(of: torchLevel) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
    }

    private var summary: String {
        var parts = [AppSettings.camera.title.components(separatedBy: " (").first ?? ""]
        if zoom > 1.01 { parts.append(String(format: "%.1f×", zoom)) }
        if torchOn { parts.append("Licht") }
        if camera.isLocked { parts.append("fixiert") }
        return parts.joined(separator: " · ")
    }
}

/// Hinweis „gesperrt“ mit Entsperren-Dialog. Wird beim Anlernen, in der ROI und in den Einstellungen gezeigt.
struct SetupLockBanner: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var trainer: Trainer
    @State private var confirm = false

    var body: some View {
        if model.isSetupLocked {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.fill").foregroundStyle(.orange)
                Text("Gesperrt, weil \(classifier.samples.count) Teile angelernt sind. Änderungen an Kamera oder ROI passen nicht mehr zu den angelernten Bildern.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Entsperren") { confirm = true }
                    .font(.caption.weight(.semibold))
            }
            .padding(8)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .confirmationDialog("Kamera und ROI entsperren?", isPresented: $confirm, titleVisibility: .visible) {
                // Während Training oder Prüfung liest die App die Bilddateien: dann nicht löschen.
                if !trainer.isTraining && !model.isBusy {
                    Button("Angelernte Bilder löschen und neu anlernen", role: .destructive) {
                        guard !trainer.isTraining, !model.isBusy else { return }
                        classifier.removeAll()
                        model.setupUnlocked = false
                    }
                }
                Button("Entsperren, Bilder behalten") { model.setupUnlocked = true }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Die angelernten Bilder wurden mit der jetzigen Kamera und ROI aufgenommen. Nach einer Änderung solltest du neu anlernen, sonst wird die Prüfung unzuverlässig. Beim nächsten Anlernen wird wieder gesperrt.")
            }
        } else if model.setupUnlocked && !classifier.samples.isEmpty {
            Label("Entsperrt: Nach Änderungen bitte neu anlernen.", systemImage: "lock.open")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}
