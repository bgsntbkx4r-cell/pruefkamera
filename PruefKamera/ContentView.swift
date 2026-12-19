import SwiftUI

/// Hauptbildschirm: Live-Bild oben, darunter je nach Modus Prüfen oder Anlernen.
/// Historie und Einstellungen öffnen sich über die Symbole oben.
struct ContentView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var roi: ROIStore
    @EnvironmentObject private var trainer: Trainer
    @EnvironmentObject private var programs: ProgramStore

    enum Mode: String, CaseIterable, Identifiable {
        case inspect = "Prüfen"
        case teach = "Anlernen"
        case roi = "ROI"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .inspect
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showPrograms = false
    @AppStorage(AppSettings.Key.showHeatmap) private var showHeatmap = true
    @AppStorage(AppSettings.Key.showOverlay) private var showOverlay = false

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
                    if showOverlay, let overlay = roi.overlayImage {
                        // Halbtransparentes Referenzbild, damit das Teil immer gleich liegt.
                        Image(uiImage: overlay)
                            .resizable()
                            .scaledToFit()
                            .opacity(0.4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                    if mode == .inspect, showHeatmap, let record = model.lastRecord, let ratios = model.lastHeatmap {
                        HeatmapOverlay(ratios: ratios, region: record.roiRect ?? CGRect(x: 0, y: 0, width: 1, height: 1),
                                       angle: record.roiAngle ?? 0)
                    }
                    roiLayer
                    VStack(spacing: 0) {
                        if mode == .inspect, model.lastRecord != nil, model.lastHeatmap != nil {
                            HeatmapToggle(isOn: $showHeatmap)
                        }
                        if roi.overlayImage != nil {
                            OverlayToggle(isOn: $showOverlay)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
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
            .navigationTitle(programs.active?.name ?? "PrüfKamera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // Programmname antippen = Programme wechseln, anlegen, kopieren.
                    Button { showPrograms = true } label: {
                        HStack(spacing: 4) {
                            Text(programs.active?.name ?? "PrüfKamera").font(.headline).lineLimit(1)
                            Image(systemName: "chevron.down.circle").font(.caption)
                        }
                        .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Programm wechseln")
                }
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
            .sheet(isPresented: $showPrograms) {
                ProgramsView()
                    .environmentObject(programs)
            }
            .sheet(isPresented: $showHistory) {
                HistoryView()
                    .environmentObject(history)
                    .environmentObject(model)
                    .environmentObject(classifier)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(programs)
                    .environmentObject(camera)
                    .environmentObject(classifier)
                    .environmentObject(history)
                    .environmentObject(roi)
                    .environmentObject(trainer)
                    .environmentObject(model)
            }
        }
        .onAppear {
            // Im Prüfbetrieb soll das Display nie ausgehen.
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start()
        }
        .onChange(of: mode) { _, newMode in
            model.info = nil
            model.error = nil
            if newMode != .inspect { model.stopAuto() }
        }
    }
}

extension ContentView {
    private var usesFeature: Bool { roi.config.tracking && roi.config.anchor == .feature }

    /// ROI über dem Live-Bild: im Modus „ROI“ bearbeitbar, beim Prüfen die zuletzt gefundene Position.
    @ViewBuilder
    var roiLayer: some View {
        if !roi.config.enabled, mode == .inspect, let defect = model.lastRecord?.defectRect {
            ROIOverlay(rect: .constant(defect), color: .red, editable: false)
        }
        if roi.config.enabled {
            switch mode {
            case .roi:
                ROIOverlay(rect: $roi.config.rect, color: .yellow, editable: !model.isSetupLocked)
                if usesFeature {
                    ROIOverlay(rect: $roi.config.featureRect, color: .cyan, editable: !model.isSetupLocked)
                }
            case .inspect:
                if let found = model.lastROI, let verdict = model.lastRecord?.verdict {
                    ROIOverlay(rect: .constant(found), color: verdict.color, editable: false, angle: model.lastAngle)
                    if usesFeature, let feature = model.lastFeature {
                        ROIOverlay(rect: .constant(feature), color: .cyan, editable: false, angle: model.lastAngle)
                    }
                    if let defect = model.lastRecord?.defectRect {
                        ROIOverlay(rect: .constant(defect), color: .red, editable: false, angle: model.lastAngle)
                    }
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
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var programs: ProgramStore
    @AppStorage(AppSettings.Key.triggerInterval) private var interval = 1.0
    @State private var showStats = false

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
                .contentShape(Rectangle())
                .onTapGesture { showStats = true }
                .sheet(isPresented: $showStats) {
                    StatsView()
                        .environmentObject(model)
                        .environmentObject(history)
                        .environmentObject(programs)
                }

            HStack(spacing: 10) {
                Button {
                    Task { await model.trigger(source: "Simulation") }
                } label: {
                    Label("Einmal", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.autoRunning)

                Button {
                    if model.autoRunning { model.stopAuto() } else { model.startAuto() }
                } label: {
                    Label(model.autoRunning ? "Stopp" : "Intervall",
                          systemImage: model.autoRunning ? "stop.fill" : "repeat")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.autoRunning ? .orange : .blue)
            }
            .controlSize(.large)

            Stepper(value: $interval, in: 0.5...60, step: 0.5) {
                Text("Intervall: \(interval, specifier: "%.1f") s")
                    .font(.callout)
            }
        }
        .onDisappear { model.stopAuto() }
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
                if let raw = record.llmState, let state = ImageState(rawValue: raw), state != .normal {
                    Label(state.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(.black.opacity(0.35), in: Capsule())
                        .foregroundStyle(.yellow)
                }
                if let hint = record.llmHint {
                    Text(hint)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                }
                Text(Self.detail(record))
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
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

extension ResultBanner {
    static func detail(_ record: InspectionRecord) -> String {
        let confidence = Int((record.confidence * 100).rounded())
        if let reason = record.llmReason, !reason.isEmpty {
            var parts = [reason]
            if record.belowMinimum == true, let minIO = record.minIOConfidence {
                // Modell sagt iO, aber unter der eingestellten iO-Freigabe: deshalb niO.
                parts.append("Modell: iO mit \(confidence) %, unter iO-Freigabe \(Int((minIO * 100).rounded())) % → niO")
            } else if record.llmConfidenceKnown != false {
                parts.append("Sicherheit \(confidence) %")
            }
            parts.append("\(record.durationMs) ms")
            return parts.joined(separator: " · ")
        }
        if record.unknown == true {
            return "Unbekannt: ähnelt keinem angelernten Teil · \(record.durationMs) ms"
        }
        if record.belowMinimum == true, let minIO = record.minIOConfidence {
            return "iO-Sicherheit \(confidence) % < \(Int((minIO * 100).rounded())) % · \(record.durationMs) ms"
        }
        if let area = record.anomalyArea, let minArea = record.minArea {
            return String(format: "Sicherheit %d %% · auffällige Fläche %.2f %% (niO ab %.2f %%) · %d ms",
                          confidence, area * 100, minArea * 100, record.durationMs)
        }
        return "Sicherheit \(confidence) % · \(record.durationMs) ms"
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

/// Training des Klassifikators und sein Ergebnis.
struct TrainingRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var trainer: Trainer
    @EnvironmentObject private var classifier: Classifier

    private var outdated: Bool {
        guard let report = trainer.report else { return false }
        return classifier.samples.contains { $0.created > report.date }
            || classifier.samples.count < report.ioCount + report.nioCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if trainer.isTraining {
                    ProgressView()
                    Text("Training läuft … das kann eine bis einige Minuten dauern.")
                        .font(.callout)
                } else if let report = trainer.report, trainer.hasModel {
                    Image(systemName: outdated ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(outdated ? .orange : .green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(accuracyText(report)).font(.callout.bold())
                        Text(detail(report)).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text("Noch kein Modell trainiert.").font(.callout)
                }
                Spacer()
            }

            Button {
                Task { await model.train() }
            } label: {
                Label(trainer.hasModel ? "Neu trainieren" : "Modell trainieren", systemImage: "brain")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(trainer.isTraining || model.isBusy)

            if let message = trainer.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func accuracyText(_ r: TrainingReport) -> String {
        var parts: [String] = []
        if let t = r.trainingAccuracy { parts.append("Training \(Int((t * 100).rounded())) %") }
        if let v = r.validationAccuracy { parts.append("Validierung \(Int((v * 100).rounded())) %") }
        return parts.isEmpty ? "Modell trainiert" : parts.joined(separator: " · ")
    }

    private func detail(_ r: TrainingReport) -> String {
        var text = "\(r.ioCount) iO / \(r.nioCount) niO · \(Int(r.seconds.rounded())) s"
        if !r.augmentations.isEmpty { text += " · " + r.augmentations.joined(separator: ", ") }
        if r.validationAccuracy == nil { text += " · zu wenige Bilder für eine Validierung" }
        if outdated { text += " · Bilder geändert, bitte neu trainieren" }
        return text
    }
}

/// Zeigt, wie gut sich die angelernten Teile trennen lassen.
struct QualityRow: View {
    @EnvironmentObject private var classifier: Classifier
    /// true: Lernqualität von „Anomalie fein“.
    var fine = false

    private var busy: Bool { fine ? classifier.isPreparingPatch : classifier.isCalibrating }
    private var quality: LearnQuality? { fine ? classifier.patchCalibration?.quality : classifier.calibration?.quality }
    private var message: String? { fine ? classifier.patchMessage : classifier.calibrationMessage }

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView()
                Text(fine ? "Bildnetz analysiert die angelernten Teile …" : "Lernqualität wird berechnet …").font(.callout)
            } else if let quality {
                Image(systemName: icon(quality))
                    .foregroundStyle(color(quality))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lernqualität: \(quality.correct) von \(quality.total) richtig")
                        .font(.callout.bold())
                    Text(detail(quality))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let message {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(message).font(.callout)
            }
            Spacer()
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func icon(_ q: LearnQuality) -> String {
        q.correct == q.total ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
    }

    private func color(_ q: LearnQuality) -> Color {
        q.correct == q.total ? .green : .orange
    }

    private func detail(_ q: LearnQuality) -> String {
        guard let nioMin = q.nioMin else {
            return String(format: "Nur iO angelernt · Schwelle %.2f · größte iO-Abweichung %.2f", q.threshold, q.ioMax)
        }
        if q.separated {
            let gap = (nioMin - q.ioMax) / max(q.ioMax, 1e-6) * 100
            return String(format: "iO und niO sauber getrennt · Abstand %.0f %% · Schwelle %.2f", gap, q.threshold)
        }
        return String(format: "iO und niO überlappen (iO bis %.2f, niO ab %.2f). Mehr Teile anlernen, ROI enger setzen oder Licht verbessern.", q.ioMax, nioMin)
    }
}

struct TeachPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var trainer: Trainer
    @AppStorage(AppSettings.Key.tool) private var toolRaw = InspectionTool.anomaly.rawValue
    @State private var confirmDeleteAll = false
    @State private var showDraft = false
    @State private var viewing: SampleInfo?

    var body: some View {
        VStack(spacing: 12) {
            CameraControls()

            HStack(spacing: 12) {
                teachButton(.io)
                teachButton(.nio)
            }

            if toolRaw == InspectionTool.classifier.rawValue {
                TrainingRow()
            } else if toolRaw == InspectionTool.patch.rawValue {
                QualityRow(fine: true)
            } else if toolRaw == InspectionTool.llm.rawValue {
                Button {
                    showDraft = true
                } label: {
                    Label("Prüftexte vom Modell erstellen lassen", systemImage: "text.badge.star")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("Das KI-Sprachmodell braucht kein Anlernen. Angelernte Teile dienen nur als Beispielbilder, wenn „Beispielbilder mitschicken“ eingeschaltet ist.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                QualityRow()
            }

            HStack {
                Text("Angelernt: \(classifier.count(.io)) iO · \(classifier.count(.nio)) niO")
                    .font(.callout)
                Spacer()
                if !classifier.samples.isEmpty {
                    // Während des Trainings liest Create ML die Bilddateien, deshalb nicht löschen.
                    Button("Alle löschen", role: .destructive) { confirmDeleteAll = true }
                        .font(.callout)
                        .disabled(trainer.isTraining)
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
                                .onTapGesture { viewing = sample }
                                .contextMenu {
                                    Button("Löschen", role: .destructive) { classifier.remove(sample) }
                                        .disabled(trainer.isTraining)
                                }
                        }
                    }
                }
                .frame(height: 76)
                Text("Antippen zum Ansehen und Blättern, lange drücken zum Löschen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if let info = model.info {
                Text(info).font(.callout).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showDraft) { LLMDraftSheet() }
        .fullScreenCover(item: $viewing) { sample in SampleViewer(start: sample.id) }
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
