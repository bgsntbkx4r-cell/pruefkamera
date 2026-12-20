import Foundation
import UIKit

/// Zähler für die Statistik. Unabhängig vom FIFO-Speicher, damit die Zahlen nicht mitschrumpfen.
struct Stats: Codable {
    var total = 0
    var io = 0
    var nio = 0
    /// Prüfzeit: Summe, kürzeste und längste (ms), seit `since`.
    var durationSum = 0
    /// Anzahl Prüfungen mit Zeitangabe (ältere Statistiken hatten keine).
    var durationCount = 0
    var durationMin: Int?
    var durationMax: Int?
    var since: Date?

    var nioRate: Double { total > 0 ? Double(nio) / Double(total) : 0 }
    var durationMean: Int? { durationCount > 0 ? durationSum / durationCount : nil }

    init() { since = Date() }

    // Ältere Statistiken ohne Zeitfelder weiter lesen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        io = try c.decodeIfPresent(Int.self, forKey: .io) ?? 0
        nio = try c.decodeIfPresent(Int.self, forKey: .nio) ?? 0
        durationSum = try c.decodeIfPresent(Int.self, forKey: .durationSum) ?? 0
        // Ältere Stände ohne Zähler: Die Summe lässt sich keiner Anzahl zuordnen und wird verworfen.
        // Der Durchschnitt beginnt mit der nächsten Prüfung neu, kürzeste und längste Zeit bleiben.
        durationCount = try c.decodeIfPresent(Int.self, forKey: .durationCount) ?? 0
        if durationCount == 0 { durationSum = 0 }
        durationMin = try c.decodeIfPresent(Int.self, forKey: .durationMin)
        durationMax = try c.decodeIfPresent(Int.self, forKey: .durationMax)
        since = try c.decodeIfPresent(Date.self, forKey: .since)
    }
}

/// Steuert Anlernen und Prüfen. `trigger(source:)` ist der zentrale Einstieg für jede Prüfung,
/// egal ob vom Knopf „Trigger simulieren“ oder später von der SPS.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var lastRecord: InspectionRecord?
    @Published private(set) var lastImage: UIImage?
    /// ROI der letzten Prüfung, nach der Nachführung (für die Anzeige im Live-Bild).
    @Published private(set) var lastROI: CGRect?
    /// Gefundenes Positions-Merkmal der letzten Prüfung.
    @Published private(set) var lastFeature: CGRect?
    /// Gefundene Drehung der letzten Prüfung (Bogenmaß).
    @Published private(set) var lastAngle: Double = 0
    /// Heatmap der letzten Prüfung (grob 3 × 3 oder fein), relativ zur Schwelle.
    @Published private(set) var lastHeatmap: [Double]?
    @Published private(set) var isBusy = false
    @Published var info: String?
    @Published var error: String?
    @Published private(set) var stats: Stats
    /// Kamera und ROI trotz angelernter Teile vorübergehend freigegeben (bis zum nächsten Anlernen).
    @Published var setupUnlocked = false

    let camera: CameraModel
    let classifier: Classifier
    let history: HistoryStore
    let roi: ROIStore
    let trainer: Trainer

    private static let statsKey = "stats"

    init(camera: CameraModel, classifier: Classifier, history: HistoryStore, roi: ROIStore, trainer: Trainer) {
        self.camera = camera
        self.classifier = classifier
        self.history = history
        self.roi = roi
        self.trainer = trainer
        if let data = UserDefaults.standard.data(forKey: Self.statsKey),
           let stored = try? JSONDecoder().decode(Stats.self, from: data) {
            stats = stored
        } else {
            stats = Stats()
        }
    }

    // MARK: Prüfen

    @discardableResult
    func trigger(source: String) async -> InspectionRecord? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }

        let start = Date()
        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return nil
        }
        let tool = AppSettings.tool
        if tool == .llm {
            return await triggerLLM(image: image, start: start, source: source)
        }
        let calibration = classifier.calibration
        let known = classifier.knownCalibration
        let unknownCheck = AppSettings.unknownCheck
        let trainedModel = trainer.model
        let patchCalibration = classifier.patchCalibration
        let patchNet = Classifier.patchNet
        switch tool {
        case .patch where patchNet == nil:
            error = "Das Bildnetz fehlt in dieser App-Version."
            return nil
        case .patch where patchCalibration == nil:
            error = classifier.isPreparingPatch
                ? "Angelernte Teile werden noch vorbereitet, bitte kurz warten."
                : (classifier.patchMessage ?? "Bitte zuerst Teile anlernen.")
            return nil
        case .anomaly where calibration == nil:
            error = classifier.calibrationMessage ?? "Bitte zuerst Teile anlernen."
            return nil
        case .classifier where trainedModel == nil:
            error = "Bitte zuerst im Modus „Anlernen“ das Modell trainieren."
            return nil
        default:
            break
        }
        let roiConfig = roi.config
        let reference = roi.reference

        do {
            let (result, roiResult, unknown) = try await Task.detached(priority: .userInitiated) {
                let roiResult = ROIProcessor.apply(image, config: roiConfig, reference: reference)
                // Teil im Suchbereich nicht gefunden → niO, ohne Klassifizierung.
                guard roiResult.found else {
                    let notFound = Classification(verdict: .nio, confidence: 1, score: .infinity,
                                                  threshold: calibration?.threshold ?? 0.5, worstTile: nil)
                    return (notFound, roiResult, false)
                }
                if tool == .patch, let patchNet, let patchCalibration {
                    let features = try patchNet.features(roiResult.image, size: patchCalibration.size)
                    return (PatchEngine.classify(features, calibration: patchCalibration), roiResult, false)
                }
                if tool == .classifier, let trainedModel {
                    // Bekannt-Prüfung: Ähnelt das Bild keinem angelernten Teil, ist es niO („Unbekannt“),
                    // egal was der Klassifikator sagt. Er kennt nur seine zwei Klassen.
                    // Auch ohne Bekannt-Prüfung berechnet: liefert die Heatmap.
                    var gate: Classification?
                    if let known {
                        let prints = try FeaturePrinter.makeSet(roiResult.image, grid: Classifier.grid)
                        gate = try Classifier.classify(prints, calibration: known)
                        if unknownCheck, let gate, gate.verdict == .nio {
                            return (gate, roiResult, true)
                        }
                    }
                    var result = try Trainer.classify(roiResult.image, model: trainedModel)
                    result.tileRatios = gate?.tileRatios
                    return (result, roiResult, false)
                }
                guard let calibration else { throw AppError(message: "Nicht angelernt.") }
                let prints = try FeaturePrinter.makeSet(roiResult.image, grid: Classifier.grid)
                let result = try Classifier.classify(prints, calibration: calibration)
                return (result, roiResult, false)
            }.value

            // Freigabeschwelle: iO nur, wenn das Werkzeug sich sicher genug ist.
            let minIO = AppSettings.minIOConfidence
            let belowMinimum = result.verdict == .io && result.confidence < minIO
            let verdict: Verdict = belowMinimum ? .nio : result.verdict

            let durationMs = Int(Date().timeIntervalSince(start) * 1000)
            let record = InspectionRecord(
                id: UUID(),
                date: Date(),
                verdict: verdict,
                confidence: result.confidence,
                durationMs: durationMs,
                source: source,
                hasImage: AppSettings.saveImages,
                roiRect: roiResult.rect,
                matchScore: roiResult.score,
                anomalyScore: result.score.isFinite ? result.score : nil,
                threshold: result.threshold,
                defectRect: verdict == .nio
                    ? (result.worstPoint.map { Self.defectRect(point: $0, roi: roiResult.rect) }
                        ?? Self.defectRect(tile: result.worstTile, roi: roiResult.rect))
                        .map { Self.rotate($0, about: roiResult.rect, angle: roiResult.angle,
                                           width: Double(image.width), height: Double(image.height)) }
                    : nil,
                belowMinimum: belowMinimum ? true : nil,
                unknown: unknown ? true : nil,
                heatmap: tool == .patch ? nil : result.tileRatios,
                minIOConfidence: minIO,
                heatmapGrid: tool == .patch ? result.tileRatios.map { Int(Double($0.count).squareRoot().rounded()) } : nil,
                tool: tool.rawValue,
                featureRect: roiResult.feature,
                anomalyArea: result.area,
                minArea: result.area != nil ? patchCalibration?.minCells.map { Double($0) / Double(max(1, (patchCalibration?.grid ?? 1) * (patchCalibration?.grid ?? 1))) } : nil,
                roiAngle: abs(roiResult.angle) > 0.001 ? roiResult.angle : nil
            )
            count(verdict, ms: record.durationMs)
            history.add(record, image: AppSettings.saveImages ? image : nil,
                        fineHeatmap: tool == .patch ? result.tileRatios : nil)
            lastHeatmap = result.tileRatios
            lastRecord = record
            lastImage = UIImage(cgImage: image)
            lastROI = roiResult.rect
            lastFeature = roiResult.feature
            lastAngle = roiResult.angle
            if roiResult.found {
                error = nil
            } else {
                error = "Teil im Suchbereich nicht gefunden (Übereinstimmung \(AppModel.percent(roiResult.score)))."
            }
            return record
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Prüfung mit dem Bild-Sprachmodell auf dem PC.
    private func triggerLLM(image: CGImage, start: Date, source: String) async -> InspectionRecord? {
        let server = AppSettings.llmServer
        guard !server.isEmpty else {
            error = "Bitte in den Einstellungen die Adresse des KI-Servers eintragen."
            return nil
        }
        let roiConfig = roi.config
        let reference = roi.reference
        let size = CGFloat(AppSettings.llmImageSize)
        var examples: [LLMExample] = []
        if AppSettings.llmExamples {
            let n = AppSettings.llmExampleCount
            for label in [Verdict.io, Verdict.nio] {
                for sample in classifier.samples.filter({ $0.label == label }).suffix(n) {
                    if let img = Classifier.loadImage(classifier.trainingImageURL(sample)),
                       let data = LLMClient.jpeg(img, maxSide: size) {
                        examples.append(LLMExample(label: label, jpeg: data))
                    }
                }
            }
        }
        let kind = AppSettings.llmMode == .question ? "Ja/Nein-Frage" : "Anweisung"
        let mode = examples.isEmpty ? kind : "\(kind) + \(examples.count) Beispiele"

        let roiResult = await Task.detached(priority: .userInitiated) {
            ROIProcessor.apply(image, config: roiConfig, reference: reference)
        }.value

        var verdict: Verdict = .nio
        var confidence = 1.0
        var confidenceKnown = false
        var reason: String?
        var llmError: String?
        var llmState: String?
        var llmHint: String?
        if !roiResult.found {
            reason = "Teil im Suchbereich nicht gefunden."
        } else if let jpeg = LLMClient.jpeg(roiResult.image, maxSide: size) {
            do {
                let answer = try await LLMClient.inspect(
                    image: jpeg, server: server, model: AppSettings.llmModel, system: AppSettings.llmSystem,
                    prompt: AppSettings.llmMode == .question ? AppSettings.llmQuestion : AppSettings.llmPrompt,
                    mode: AppSettings.llmMode, yesMeans: AppSettings.llmYesMeans, part: AppSettings.llmPart,
                    examples: examples, timeout: AppSettings.llmTimeout)
                verdict = answer.verdict
                confidenceKnown = answer.confidence != nil
                confidence = answer.confidence ?? 1
                reason = answer.reason
                llmState = answer.state?.rawValue
                llmHint = answer.hint
            } catch {
                llmError = error.localizedDescription
                reason = "Keine KI-Antwort, deshalb niO."
            }
        } else {
            llmError = "Bild konnte nicht verpackt werden."
        }

        let minIO = AppSettings.minIOConfidence
        // Ohne Wahrscheinlichkeit vom Server gilt die iO-Freigabeschwelle nicht.
        let belowMinimum = confidenceKnown && verdict == .io && confidence < minIO
        if belowMinimum { verdict = .nio }
        let durationMs = Int(Date().timeIntervalSince(start) * 1000)
        let record = InspectionRecord(
            id: UUID(), date: Date(), verdict: verdict, confidence: confidence, durationMs: durationMs,
            source: source, hasImage: AppSettings.saveImages,
            roiRect: roiResult.rect, matchScore: roiResult.score,
            belowMinimum: belowMinimum ? true : nil, minIOConfidence: minIO,
            tool: InspectionTool.llm.rawValue, featureRect: roiResult.feature,
            roiAngle: abs(roiResult.angle) > 0.001 ? roiResult.angle : nil,
            llmReason: reason, llmMode: mode, llmError: llmError,
            llmConfidenceKnown: confidenceKnown,
            llmState: llmState, llmHint: (llmHint?.isEmpty ?? true) ? nil : llmHint
        )
        count(verdict, ms: record.durationMs)
        history.add(record, image: AppSettings.saveImages ? image : nil)
        lastHeatmap = nil
        lastRecord = record
        lastImage = UIImage(cgImage: image)
        lastROI = roiResult.rect
        lastFeature = roiResult.feature
        lastAngle = roiResult.angle
        error = llmError ?? (roiResult.found ? nil : "Teil im Suchbereich nicht gefunden (Übereinstimmung \(AppModel.percent(roiResult.score))).")
        return record
    }

    private func count(_ verdict: Verdict, ms: Int) {
        stats.total += 1
        if verdict == .io { stats.io += 1 } else { stats.nio += 1 }
        stats.durationSum += ms
        stats.durationCount += 1
        stats.durationMin = min(stats.durationMin ?? ms, ms)
        stats.durationMax = max(stats.durationMax ?? ms, ms)
        saveStats()
    }

    /// Nach einem Programmwechsel: Anzeige leeren und Statistik des neuen Programms laden.
    func reloadForProgram() {
        stopAuto()
        setupUnlocked = false
        lastRecord = nil
        lastImage = nil
        lastROI = nil
        lastFeature = nil
        lastAngle = 0
        lastHeatmap = nil
        info = nil
        error = nil
        if let data = UserDefaults.standard.data(forKey: Self.statsKey),
           let stored = try? JSONDecoder().decode(Stats.self, from: data) {
            stats = stored
        } else {
            stats = Stats()
        }
    }

    func resetStats() {
        stats = Stats()
        lastRecord = nil
        lastImage = nil
        lastROI = nil
        lastFeature = nil
        lastAngle = 0
        lastHeatmap = nil
        saveStats()
    }

    private func saveStats() {
        if let data = try? JSONEncoder().encode(stats) {
            UserDefaults.standard.set(data, forKey: Self.statsKey)
        }
    }

    // MARK: Anlernen

    func teach(_ label: Verdict) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return
        }
        let roiConfig = roi.config
        let reference = roi.reference
        do {
            let (prints, cropped) = try await Task.detached(priority: .userInitiated) {
                let roiResult = ROIProcessor.apply(image, config: roiConfig, reference: reference)
                guard roiResult.found else {
                    throw AppError(message: "Teil im Suchbereich nicht gefunden (Übereinstimmung \(AppModel.percent(roiResult.score))). Nicht angelernt.")
                }
                return (try FeaturePrinter.makeSet(roiResult.image, grid: Classifier.grid), roiResult.image)
            }.value
            let wasEmpty = classifier.samples.isEmpty
            try classifier.add(label: label, prints: prints, image: cropped)
            error = nil
            info = "\(label.rawValue)-Teil angelernt (\(classifier.count(label)) insgesamt)."
            afterTeach(label: label, image: image, wasEmpty: wasEmpty)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: KI-Sprachmodell: Texte vorschlagen lassen

    /// Nimmt das aktuelle Kamerabild (ROI-Ausschnitt) als iO-Bild und lässt das Modell die Prüftexte vorschlagen.
    /// Optional geht das zuletzt angelernte niO-Teil als Gegenbeispiel mit.
    func draftLLMTexts(focus: String, scope: LLMClient.Scope, withNIO: Bool) async throws -> LLMClient.Draft {
        guard !AppSettings.llmServer.isEmpty else {
            throw AppError(message: "Bitte zuerst in den Einstellungen die Adresse des KI-Servers eintragen.")
        }
        guard let image = await camera.captureFrame() else { throw AppError(message: "Kein Kamerabild erhalten.") }
        let roiConfig = roi.config
        let reference = roi.reference
        let roiResult = await Task.detached(priority: .userInitiated) {
            ROIProcessor.apply(image, config: roiConfig, reference: reference)
        }.value
        guard roiResult.found else { throw AppError(message: "Teil im Suchbereich nicht gefunden.") }
        let size = CGFloat(AppSettings.llmImageSize)
        guard let io = LLMClient.jpeg(roiResult.image, maxSide: size) else { throw AppError(message: "Bild konnte nicht verpackt werden.") }
        var nio: Data?
        if withNIO, let sample = classifier.samples.last(where: { $0.label == .nio }),
           let img = Classifier.loadImage(classifier.trainingImageURL(sample)) {
            nio = LLMClient.jpeg(img, maxSide: size)
        }
        return try await LLMClient.describe(io: io, nio: nio, focus: focus, scope: scope, server: AppSettings.llmServer,
                                            model: AppSettings.llmModel, timeout: AppSettings.llmTimeout)
    }

    /// Ein Bild aus der Historie (z. B. falsch bewertet) mit der richtigen Klasse anlernen.
    /// Das gespeicherte Bild ist das volle Kamerabild; ROI und Nachführung werden wie beim Anlernen angewendet.
    func teachFromHistory(_ record: InspectionRecord, as label: Verdict) async {
        guard !isBusy else { return }
        guard let image = Classifier.loadImage(history.imageURL(record)) else {
            error = "Zu dieser Prüfung ist kein Bild gespeichert."
            return
        }
        isBusy = true
        defer { isBusy = false }
        let roiConfig = roi.config
        let reference = roi.reference
        do {
            let (prints, cropped) = try await Task.detached(priority: .userInitiated) {
                let roiResult = ROIProcessor.apply(image, config: roiConfig, reference: reference)
                guard roiResult.found else {
                    throw AppError(message: "Teil im Suchbereich nicht gefunden. Nicht angelernt.")
                }
                return (try FeaturePrinter.makeSet(roiResult.image, grid: Classifier.grid), roiResult.image)
            }.value
            let wasEmpty = classifier.samples.isEmpty
            try classifier.add(label: label, prints: prints, image: cropped)
            error = nil
            info = "Bild aus der Historie als \(label.rawValue) angelernt (\(classifier.count(label)) insgesamt)."
            afterTeach(label: label, image: image, wasEmpty: wasEmpty)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Gemeinsame Schritte nach jedem Anlernen (Kamera oder Historie): Referenzbild-Overlay,
    /// Einrichtung wieder sperren und Belichtung fixieren, falls sie frei ist.
    private func afterTeach(label: Verdict, image: CGImage, wasEmpty: Bool) {
        if label == .io { roi.setOverlay(image) }
        let wasUnlocked = setupUnlocked
        setupUnlocked = false
        if !camera.isLocked {
            // Sobald Teile angelernt sind, sollen alle Aufnahmen gleich belichtet sein.
            camera.setLocked(true)
            info! += " Belichtung und Fokus wurden fixiert, Kamera und ROI sind gesperrt."
        } else if wasEmpty || wasUnlocked {
            info! += " Kamera und ROI sind jetzt gesperrt."
        }
    }

    // MARK: Training

    func train() async {
        stopAuto()
        await trainer.train(files: classifier.trainingFiles())
    }

    // MARK: ROI

    /// Nimmt das aktuelle Kamerabild als Referenz für die Positionssuche auf.
    func captureReference() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        guard let image = await camera.captureFrame() else {
            error = "Kein Kamerabild erhalten."
            return
        }
        roi.setReference(image)
        lastROI = nil
        lastFeature = nil
        lastAngle = 0
        error = nil
        info = "Referenzbild gespeichert."
    }

    nonisolated static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        return "\(Int((value * 100).rounded())) %"
    }

    /// Auffälligstes Rasterfeld als normiertes Rechteck im Gesamtbild.
    nonisolated static func defectRect(tile: Int?, roi: CGRect?) -> CGRect? {
        guard let tile else { return nil }
        let base = roi ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = Classifier.grid
        return Classifier.tileRect(row: tile / grid, col: tile % grid, grid: grid, in: base)
    }

    /// Dreht die Lage eines Rechtecks um den Mittelpunkt der ROI (Größe bleibt, Anzeige dreht mit).
    nonisolated static func rotate(_ r: CGRect, about roi: CGRect?, angle: Double, width: Double, height: Double) -> CGRect {
        guard let roi, abs(angle) > 0.001 else { return r }
        let v = CGPoint(x: (r.midX - roi.midX) * width, y: (r.midY - roi.midY) * height)
        let m = ROIProcessor.rotate(v, angle)
        return CGRect(x: roi.midX + m.x / width - r.width / 2, y: roi.midY + m.y / height - r.height / 2,
                      width: r.width, height: r.height)
    }

    /// Bereich um die auffälligste Stelle (normiert innerhalb der ROI) als Rechteck im Gesamtbild.
    nonisolated static func defectRect(point: CGPoint, roi: CGRect?) -> CGRect {
        let base = roi ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let w = base.width / 6
        let h = base.height / 6
        let x = min(max(base.minX + point.x * base.width - w / 2, base.minX), base.maxX - w)
        let y = min(max(base.minY + point.y * base.height - h / 2, base.minY), base.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Intervall-Trigger

    @Published private(set) var autoRunning = false
    private var autoTask: Task<Void, Never>?

    /// Löst im eingestellten Intervall aus. Dauert eine Prüfung länger, folgt die nächste sofort.
    func startAuto() {
        guard autoTask == nil else { return }
        autoRunning = true
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let start = Date()
                await self.trigger(source: "Intervall")
                let wait = max(0.02, AppSettings.triggerInterval - Date().timeIntervalSince(start))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    func stopAuto() {
        autoTask?.cancel()
        autoTask = nil
        autoRunning = false
    }
}
