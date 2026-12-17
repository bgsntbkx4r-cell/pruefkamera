import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.Key.torchOn) private var torchOn = false
    @AppStorage(AppSettings.Key.torchLevel) private var torchLevel = 0.5
    @AppStorage(AppSettings.Key.fifoMax) private var fifoMax = 200
    @AppStorage(AppSettings.Key.saveImages) private var saveImages = true
    @AppStorage(AppSettings.Key.tolerance) private var tolerance = 1.2

    @State private var confirmReset = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (Build \(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("iPhone-Licht", isOn: $torchOn)
                    if torchOn {
                        VStack(alignment: .leading) {
                            Text("Helligkeit \(Int(torchLevel * 100)) %")
                            Slider(value: $torchLevel, in: 0.05...1.0, step: 0.05)
                        }
                    }
                    Button(camera.isLocked ? "Belichtung und Fokus freigeben" : "Belichtung und Fokus fixieren") {
                        camera.setLocked(!camera.isLocked)
                    }
                } header: {
                    Text("Kamera")
                } footer: {
                    Text("Richte Teil und Licht ein, warte bis das Bild scharf ist, und fixiere dann. So sehen alle Aufnahmen gleich aus. Nach einem Neustart der App bitte erneut fixieren.")
                }

                Section {
                    Stepper("Max. Einträge: \(fifoMax)", value: $fifoMax, in: 10...5000, step: 10)
                    Toggle("Bilder speichern", isOn: $saveImages)
                    LabeledContent("Belegt", value: "\(history.records.count) Einträge")
                } header: {
                    Text("Speicher (FIFO)")
                } footer: {
                    Text("Ist der Speicher voll, wird die älteste Prüfung samt Bild gelöscht.")
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("Toleranz \(tolerance, specifier: "%.2f")")
                        Slider(value: $tolerance, in: 1.0...3.0, step: 0.05)
                    }
                } header: {
                    Text("Bewertung")
                } footer: {
                    Text("Gilt nur, wenn ausschließlich iO-Teile angelernt sind: Schwelle = größte Abweichung der iO-Teile × Toleranz. Sind auch niO-Teile angelernt, legt die App die Schwelle selbst so fest, dass sich iO und niO am besten trennen.")
                }

                Section("Statistik") {
                    Button("Statistik zurücksetzen", role: .destructive) { confirmReset = true }
                }

                Section("Info") {
                    LabeledContent("Version", value: versionText)
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .onChange(of: torchOn) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
            .onChange(of: torchLevel) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
            .onChange(of: fifoMax) { _, _ in history.trim() }
            .onChange(of: tolerance) { _, _ in classifier.recalibrate() }
            .confirmationDialog("Statistik auf 0 setzen?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Zurücksetzen", role: .destructive) { model.resetStats() }
            }
        }
    }
}
