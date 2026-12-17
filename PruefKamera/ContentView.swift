import SwiftUI

/// Hauptbildschirm: Live-Bild oben, darunter je nach Modus Prüfen oder Anlernen.
/// Historie und Einstellungen öffnen sich über die Symbole oben.
struct ContentView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var roi: ROIStore

    enum Mode: String, CaseIterable, Identifiable {
        case inspect = "Prüfen"
        case teach = "Anlernen"
        case roi = "ROI"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .inspect
    @State private var showHistory = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Modus", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                ZStack(alignment: .topLeading) {
                    CameraPreview(session: camera.session)
                    roiLayer
                    if camera.isLocked {
                        Label("Belichtung fixiert", systemImage: "lock.fill")
                            .font(.caption)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(8)
                    }
                    if !camera.isRunning {
                        Text(camera.status)
                            .foregroundStyle(.white)
                            .padding()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)

                Group {
                    switch mode {
                    case .inspect: InspectPanel()
                    case .teach: TeachPanel()
                    case .roi: ROIPanel()
                    }
                }
                .padding()
            }
            .navigationTitle("PrüfKamera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("Historie")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Einstellungen")
                }
            }
            .sheet(isPresented: $showHistory) {
                HistoryView()
                    .environmentObject(history)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(camera)
                    .environmentObject(classifier)
                    .environmentObject(history)
                    .environmentObject(roi)
                    .environmentObject(model)
            }
        }
        .onAppear {
            // Im Prüfbetrieb soll das Display nie ausgehen.
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start()
        }
        .onChange(of: mode) { _, _ in
            model.info = nil
            model.error = nil
        }
    }
}

extension ContentView {
    /// ROI über dem Live-Bild: im Modus „ROI“ bearbeitbar, beim Prüfen die zuletzt gefundene Position.
    @ViewBuilder
    var roiLayer: some View {
        if roi.config.enabled {
            switch mode {
            case .roi:
                ROIOverlay(rect: $roi.config.rect, color: .yellow, editable: true)
            case .inspect:
                if let found = model.lastROI, let verdict = model.lastRecord?.verdict {
                    ROIOverlay(rect: .constant(found), color: verdict.color, editable: false)
                } else {
                    ROIOverlay(rect: .constant(roi.config.rect), color: .yellow, editable: false)
                }
            case .teach:
                ROIOverlay(rect: .constant(roi.config.rect), color: .yellow, editable: false)
            }
        }
    }
}

// MARK: - Prüfen

struct InspectPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            ResultBanner(record: model.lastRecord)

            if let error = model.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            StatsRow(stats: model.stats)

            Button {
                Task { await model.trigger(source: "Simulation") }
            } label: {
                Label("Trigger simulieren", systemImage: "bolt.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isBusy)
        }
    }
}

struct ResultBanner: View {
    let record: InspectionRecord?

    var body: some View {
        VStack(spacing: 4) {
            Text(record?.verdict.rawValue ?? "Bereit")
                .font(.system(size: 56, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            if let record {
                Text("Sicherheit \(Int((record.confidence * 100).rounded())) % · \(record.durationMs) ms")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text("Warte auf Trigger")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(record?.verdict.color ?? Color.gray, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct StatsRow: View {
    let stats: Stats

    var body: some View {
        HStack(spacing: 8) {
            StatBox(title: "Gesamt", value: "\(stats.total)")
            StatBox(title: "iO", value: "\(stats.io)", color: .green)
            StatBox(title: "niO", value: "\(stats.nio)", color: .red)
            StatBox(title: "niO-Quote", value: String(format: "%.1f %%", stats.nioRate * 100))
        }
    }
}

struct StatBox: View {
    let title: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(color)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Anlernen

struct TeachPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier
    @State private var confirmDeleteAll = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                teachButton(.io)
                teachButton(.nio)
            }

            HStack {
                Text("Angelernt: \(classifier.count(.io)) iO · \(classifier.count(.nio)) niO")
                    .font(.callout)
                Spacer()
                if !classifier.samples.isEmpty {
                    Button("Alle löschen", role: .destructive) { confirmDeleteAll = true }
                        .font(.callout)
                }
            }

            if classifier.samples.isEmpty {
                Text("Leg ein Teil unter die Kamera und tippe auf „Als iO anlernen“ oder „Als niO anlernen“. Für den Anfang reichen etwa 5 Teile je Klasse. Lernst du nur iO-Teile an, gilt alles Abweichende als niO.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(Array(classifier.samples.reversed())) { sample in
                            SampleThumbnail(url: classifier.thumbnailURL(sample), label: sample.label)
                                .contextMenu {
                                    Button("Löschen", role: .destructive) { classifier.remove(sample) }
                                }
                        }
                    }
                }
                .frame(height: 76)
                Text("Lange drücken, um ein einzelnes Bild zu löschen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if let info = model.info {
                Text(info).font(.callout).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Alle angelernten Bilder löschen?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Alle löschen", role: .destructive) { classifier.removeAll() }
        }
    }

    private func teachButton(_ label: Verdict) -> some View {
        Button {
            Task { await model.teach(label) }
        } label: {
            Text("Als \(label.rawValue) anlernen")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(label.color)
        .controlSize(.large)
        .disabled(model.isBusy)
    }
}

struct SampleThumbnail: View {
    let url: URL
    let label: Verdict

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.gray
            }
            Text(label.rawValue)
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .background(label.color, in: RoundedRectangle(cornerRadius: 4))
                .padding(3)
        }
        .frame(width: 56, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
