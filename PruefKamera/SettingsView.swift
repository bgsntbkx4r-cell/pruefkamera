import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var programs: ProgramStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.Key.torchOn) private var torchOn = false
    @AppStorage(AppSettings.Key.torchLevel) private var torchLevel = 0.5
    @AppStorage(AppSettings.Key.fifoMax) private var fifoMax = 200
    @AppStorage(AppSettings.Key.saveImages) private var saveImages = true
    @AppStorage(AppSettings.Key.tolerance) private var tolerance = 1.2

    @AppStorage(AppSettings.Key.tool) private var toolRaw = InspectionTool.anomaly.rawValue
    @AppStorage("aug_exposure") private var augExposure = true
    @AppStorage("aug_blur") private var augBlur = true
    @AppStorage("aug_noise") private var augNoise = true
    @AppStorage("aug_crop") private var augCrop = true
    @AppStorage("aug_rotation") private var augRotation = true
    @AppStorage("aug_flip") private var augFlip = false

    @AppStorage(AppSettings.Key.minIOConfidence) private var minIOConfidence = 0.5
    @AppStorage(AppSettings.Key.camera) private var cameraRaw = CameraChoice.wide.rawValue
    @AppStorage(AppSettings.Key.zoom) private var zoom = 1.0
    @AppStorage(AppSettings.Key.manualFocus) private var manualFocus = false
    @AppStorage(AppSettings.Key.lensPosition) private var lensPosition = 0.5
    @AppStorage(AppSettings.Key.unknownCheck) private var unknownCheck = true
    @AppStorage(AppSettings.Key.unknownTolerance) private var unknownTolerance = 1.5
    @State private var confirmReset = false
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var exportHistoryImages = true
    @State private var exportSamples = true
    @State private var exportOnlyNIO = false
    @State private var exportRange = ExportRange.all
    @State private var exportFrom = Calendar.current.startOfDay(for: Date())
    @State private var exportTo = Date()
    @State private var pdfURL: URL?
    @State private var pdfError: String?

    enum ExportRange: String, CaseIterable, Identifiable {
        case all = "Alles", today = "Heute", week = "7 Tage", custom = "Zeitraum"
        var id: String { rawValue }
    }

    private var exportOptions: Exporter.Options {
        var o = Exporter.Options(includeHistoryImages: exportHistoryImages)
        o.programName = programs.active?.name ?? ""
        o.onlyNIO = exportOnlyNIO
        o.includeSamples = exportSamples
        switch exportRange {
        case .all: break
        case .today: o.from = Calendar.current.startOfDay(for: Date())
        case .week: o.from = Calendar.current.date(byAdding: .day, value: -7, to: Date())
        case .custom:
            o.from = exportFrom
            o.to = exportTo
        }
        return o
    }

    private var exportCount: Int { history.records.filter { exportOptions.includes($0) }.count }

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
                    Picker("Werkzeug", selection: $toolRaw) {
                        ForEach(InspectionTool.allCases) { tool in
                            Text(tool.title).tag(tool.rawValue)
                        }
                    }
                } header: {
                    Text("Prüfwerkzeug")
                } footer: {
                    Text("Anomalie: lernt, wie iO aussieht, und meldet jede Abweichung. Dafür reichen iO-Teile, und es findet auch unbekannte Fehler. Klassifizierung: trainiert ein Modell auf iO und niO. Das ist trennschärfer bei bekannten Fehlern, braucht aber genug niO-Beispiele und ein Training. Anomalie fein: wie Anomalie, aber ein Bildnetz vergleicht jede kleine Bildstelle einzeln. Findet kleine Fehler und zeigt sie in einer feinen Heatmap.")
                }

                if toolRaw == InspectionTool.patch.rawValue {
                    PatchSettingsSection()
                }
                if toolRaw == InspectionTool.llm.rawValue {
                    LLMSettingsSection()
                }

                if toolRaw == InspectionTool.classifier.rawValue {
                    Section {
                        Toggle("Unbekanntes als niO", isOn: $unknownCheck)
                        if unknownCheck {
                            VStack(alignment: .leading) {
                                Text("Toleranz \(unknownTolerance, specifier: "%.2f")")
                                Slider(value: $unknownTolerance, in: 1.0...3.0, step: 0.05)
                            }
                        }
                    } header: {
                        Text("Bekannt-Prüfung")
                    } footer: {
                        Text("Vor der Klassifizierung wird jedes Bild mit allen angelernten Teilen verglichen, iO und niO. Ähnelt es keinem davon, z. B. bei leerer Unterlage, Hand oder Fremdteil, ist das Ergebnis niO mit dem Hinweis „Unbekannt“. Kleiner = strenger. Die Schwelle ist die größte Abweichung unter den angelernten Teilen × Toleranz.")
                    }

                    Section {
                        Toggle("Helligkeit", isOn: $augExposure)
                        Toggle("Unschärfe", isOn: $augBlur)
                        Toggle("Rauschen", isOn: $augNoise)
                        Toggle("Ausschnitt / Verschiebung", isOn: $augCrop)
                        Toggle("Drehung", isOn: $augRotation)
                        Toggle("Spiegelung", isOn: $augFlip)
                    } header: {
                        Text("Training: Datenaugmentation")
                    } footer: {
                        Text("Beim Training wird jedes Bild künstlich verändert. So lernt das Modell, dass z. B. Helligkeit egal ist und nur der Fehler zählt. Jede Option verlängert das Training. Spiegelung nur einschalten, wenn das Teil symmetrisch ist. Danach neu trainieren.")
                    }
                }

                Section {
                    SetupLockBanner()
                    Group {
                    Picker("Kamera", selection: $cameraRaw) {
                        ForEach(camera.availableChoices) { choice in
                            Text(choice.title).tag(choice.rawValue)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Zoom \(zoom, specifier: "%.1f")×")
                        Slider(value: $zoom, in: 1...5, step: 0.1)
                    }
                    if let cm = camera.minimumFocusCM {
                        LabeledContent("Kürzester Fokusabstand", value: String(format: "ca. %.0f cm", cm))
                    }
                    Toggle("Fokus manuell", isOn: $manualFocus)
                    if manualFocus {
                        VStack(alignment: .leading) {
                            Text("Fokus: nah ← → fern")
                            Slider(value: $lensPosition, in: 0...1, step: 0.01)
                        }
                    }
                }
                .disabled(model.isSetupLocked)
                } header: {
                    Text("Kamera und Optik")
                } footer: {
                    Text("Makro nutzt die Ultraweitwinkel-Kamera und schneidet das Bild auf den normalen Bildwinkel zu, so wie die Kamera-App. Damit kommst du nah ans Teil und es bleibt scharf. Zoom ist digital. Nach einem Kamerawechsel bitte die ROI neu einrichten und die Teile neu anlernen.")
                }

                Section {
                    Group {
                    Toggle("iPhone-Licht", isOn: $torchOn)
                    if torchOn {
                        VStack(alignment: .leading) {
                            Text("Helligkeit \(Int(torchLevel * 100)) %")
                            Slider(value: $torchLevel, in: 0.05...1.0, step: 0.05)
                        }
                    }
                }
                .disabled(model.isSetupLocked)
                    // Fixieren bleibt auch bei gesperrter Einrichtung möglich, Freigeben nicht.
                    Button(camera.isLocked ? "Belichtung und Fokus freigeben" : "Belichtung und Fokus fixieren") {
                        camera.setLocked(!camera.isLocked)
                    }
                    .disabled(model.isSetupLocked && camera.isLocked)
                } header: {
                    Text("Licht und Belichtung")
                } footer: {
                    Text("Richte Teil und Licht ein, warte bis das Bild scharf ist, und fixiere dann. So sehen alle Aufnahmen gleich aus. Die Fixierung wird mit dem Programm gespeichert und nach einem Neustart mit denselben Werten (Belichtungszeit, ISO, Weißabgleich, Fokus) wiederhergestellt. Beim ersten Anlernen fixiert die App automatisch. Sind Teile angelernt, sind Kamera, Licht und ROI gesperrt; entsperren kannst du im Modus „Anlernen“ unter „Kamera einstellen“.")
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
                        Text("iO nur ab Sicherheit \(Int((minIOConfidence * 100).rounded())) %")
                        Slider(value: $minIOConfidence, in: 0.5...0.99, step: 0.01)
                    }
                } header: {
                    Text("iO-Freigabe")
                } footer: {
                    Text("Ein Teil wird nur dann als iO bewertet, wenn das Werkzeug mindestens so sicher ist. Sonst ist es niO, und im Ergebnis steht, dass die iO-Sicherheit unter der Schwelle lag. 50 % bedeutet: keine zusätzliche Hürde. Bei „Klassifizierung“ ist die Sicherheit die Modellwahrscheinlichkeit, bei „Anomalie“ der Abstand zur Schwelle.")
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

                Section {
                    Picker("Zeitraum", selection: $exportRange) {
                        ForEach(ExportRange.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if exportRange == .custom {
                        DatePicker("Von", selection: $exportFrom)
                        DatePicker("Bis", selection: $exportTo)
                    }
                    Toggle("Nur niO-Prüfungen", isOn: $exportOnlyNIO)
                    LabeledContent("Ausgewählt", value: "\(exportCount) Prüfungen")
                    Button {
                        pdfError = nil
                        pdfURL = nil
                        do {
                            pdfURL = try Report.makePDF(model: model, options: exportOptions)
                        } catch {
                            pdfError = "Bericht fehlgeschlagen: \(error.localizedDescription)"
                        }
                    } label: {
                        Label("PDF-Prüfbericht erstellen", systemImage: "doc.richtext")
                    }
                    if let pdfURL {
                        ShareLink(item: pdfURL) {
                            Label("Bericht teilen (\(fileSize(pdfURL)))", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let pdfError {
                        Text(pdfError).foregroundStyle(.red)
                    }
                } header: {
                    Text("Bericht und Export: \(programs.active?.name ?? "")")
                } footer: {
                    Text("Gilt für das aktive Programm. Der PDF-Bericht enthält Statistik, Prüfzeit und alle niO-Prüfungen im Zeitraum mit Uhrzeit, Bild und Begründung. Zum Weitergeben per Mail oder AirDrop.")
                }

                Section {
                    Toggle("Angelernte Bilder mitnehmen", isOn: $exportSamples)
                    Toggle("Bilder der Historie mitnehmen", isOn: $exportHistoryImages)
                    Button {
                        Task {
                            exporting = true
                            exportError = nil
                            exportURL = nil
                            do {
                                exportURL = try await Exporter.makeExport(model: model, options: exportOptions)
                            } catch {
                                exportError = "Export fehlgeschlagen: \(error.localizedDescription)"
                            }
                            exporting = false
                        }
                    } label: {
                        HStack {
                            Text("Export erstellen")
                            if exporting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(exporting)
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Export teilen (\(fileSize(exportURL)))", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let exportError {
                        Text(exportError).foregroundStyle(.red)
                    }
                } header: {
                    Text("ZIP-Export")
                } footer: {
                    Text("Zeitraum und „Nur niO“ von oben gelten auch hier. Packt angelernte Bilder mit Klasse, alle Einstellungen, Trainingsbericht, Lernqualität, ROI und die gewählten Prüfungen mit Bewertungen in eine ZIP-Datei. Über „Teilen“ kannst du sie per AirDrop, Mail oder in die Dateien-App schicken und hier im Chat hochladen.")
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
            .onChange(of: cameraRaw) { _, _ in camera.selectCamera(AppSettings.camera) }
            .onChange(of: zoom) { _, _ in camera.applyLens() }
            .onChange(of: manualFocus) { _, _ in camera.applyLens() }
            .onChange(of: lensPosition) { _, _ in camera.applyLens() }
            .onChange(of: torchOn) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
            .onChange(of: torchLevel) { _, _ in camera.setTorch(on: torchOn, level: torchLevel) }
            .onChange(of: fifoMax) { _, _ in history.trim() }
            .onChange(of: tolerance) { _, _ in classifier.recalibrate() }
            .onChange(of: unknownTolerance) { _, _ in classifier.recalibrate() }
            .onChange(of: toolRaw) { _, _ in classifier.recalibratePatch() }
            .confirmationDialog("Statistik auf 0 setzen?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Zurücksetzen", role: .destructive) { model.resetStats() }
            }
        }
    }

    private func fileSize(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Einstellungen für „Anomalie fein“ (eigene View, damit der Compiler die Einstellungsseite schnell prüft).
struct PatchSettingsSection: View {
    @EnvironmentObject private var classifier: Classifier
    @AppStorage(AppSettings.Key.patchSize) private var patchSize = 448
    @AppStorage(AppSettings.Key.patchAreaRule) private var patchAreaRule = true
    @AppStorage(AppSettings.Key.patchFactor) private var patchFactor = 1.1
    @AppStorage(AppSettings.Key.patchMinArea) private var patchMinArea = 0.002

    var body: some View {
        Group {
                Section {
                    Picker("Auflösung", selection: $patchSize) {
                        ForEach(PatchNet.sizes, id: \.self) { size in
                            let grid = PatchNet.grid(forSize: size)
                            Text("\(grid) × \(grid)\(size == 448 ? " (empfohlen)" : size >= 640 ? " (langsamer)" : "")").tag(size)
                        }
                    }
                    Toggle("Flächen-Regel (nur iO angelernt)", isOn: $patchAreaRule)
                    if patchAreaRule {
                        VStack(alignment: .leading) {
                            Text("Empfindlichkeit: Faktor \(patchFactor, specifier: "%.2f")")
                            Slider(value: $patchFactor, in: 0.9...2.0, step: 0.05)
                        }
                        VStack(alignment: .leading) {
                            Text("Mindestfläche \(patchMinArea * 100, specifier: "%.2f") % der ROI")
                            Slider(value: $patchMinArea, in: 0.0005...0.02, step: 0.0005)
                        }
                    }
                    if Classifier.patchNet == nil {
                        Text("Das Bildnetz fehlt in dieser App-Version.").foregroundStyle(.red)
                    }
                } header: {
                    Text("Anomalie fein")
                } footer: {
                    Text("Anzahl der Bildstellen, die einzeln geprüft werden, je Seite der ROI. Feiner findet kleinere Fehler, braucht aber mehr Prüfzeit und Speicher. Nach einer Änderung werden die angelernten Teile automatisch neu analysiert. Flächen-Regel (empfohlen, wenn nur iO-Teile angelernt sind): Die Schwelle je Stelle kommt aus allen Stellen aller iO-Teile, nicht nur aus dem ungewöhnlichsten Bild. niO erst, wenn eine zusammenhängende Fläche über der Schwelle liegt, die mindestens so groß ist wie die Mindestfläche. Faktor größer = weniger empfindlich. Ohne Flächen-Regel gilt die Toleranz unter „Bewertung“. Sind niO-Teile angelernt, legt die App die Schwelle selbst zwischen iO und niO.")
                }

        }
        .onChange(of: patchSize) { _, _ in classifier.recalibratePatch() }
        .onChange(of: patchAreaRule) { _, _ in classifier.recalibratePatch() }
        .onChange(of: patchFactor) { _, _ in classifier.recalibratePatch() }
        .onChange(of: patchMinArea) { _, _ in classifier.recalibratePatch() }
    }
}
