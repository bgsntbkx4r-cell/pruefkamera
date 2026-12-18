// Vergleichstest der PrüfKamera-Werkzeuge auf dem öffentlichen Datensatz MVTec AD.
//
// MVTec AD: Bergmann et al., „The MVTec Anomaly Detection Dataset“, IJCV 2021 / CVPR 2019.
// Lizenz CC BY-NC-SA 4.0, nur nicht-kommerzielle Nutzung. Der Datensatz wird nicht im Repo gespeichert.
//
// Aufruf:
//   swift run -c release mvtec-benchmark --data <mvtec-Ordner> --out <Ergebnis-Ordner>
//        [--categories bottle,screw] [--shots 20,0] [--folds 3] [--no-classifier] [--no-augmentation]
//   --shots: Anzahl iO-Trainingsbilder für „Anomalie“; 0 = alle Trainingsbilder.
//   --backbone <PatchBackbone.mlpackage> [--patch-size 224] [--only-patch]: zusätzlich „Anomalie fein“ testen.

import CoreGraphics
import CreateML
import Foundation
import ImageIO
import PruefCore
import Vision

// MARK: - Argumente

struct Options {
    var data = URL(fileURLWithPath: "mvtec")
    var out = URL(fileURLWithPath: "results")
    var categories: [String] = [
        "bottle", "cable", "capsule", "carpet", "grid", "hazelnut", "leather", "metal_nut",
        "pill", "screw", "tile", "toothbrush", "transistor", "wood", "zipper",
    ]
    var shots: [Int] = [20, 0]
    var folds = 3
    var classifier = true
    var augmentation = true
    /// Merkmale nacheinander statt parallel berechnen (langsamer, aber robuster).
    var serial = false
    /// Nur den Bericht aus den vorhandenen ergebnis-<kategorie>.json erzeugen.
    var reportOnly = false
    /// Bildnetz für „Anomalie fein“ (.mlpackage oder .mlmodelc); nil = nicht testen.
    var backbone: URL?
    var patchSize = 224
    /// Nur „Anomalie fein“ testen (ohne Vision-Anomalie und Klassifizierung).
    var onlyPatch = false

    static func parse() -> Options {
        var o = Options()
        var args = Array(CommandLine.arguments.dropFirst())
        while !args.isEmpty {
            let key = args.removeFirst()
            func value() -> String { args.isEmpty ? "" : args.removeFirst() }
            switch key {
            case "--data": o.data = URL(fileURLWithPath: value())
            case "--out": o.out = URL(fileURLWithPath: value())
            case "--categories":
                let v = value()
                if !v.isEmpty && v != "all" { o.categories = v.split(separator: ",").map(String.init) }
            case "--shots": o.shots = value().split(separator: ",").compactMap { Int($0) }
            case "--folds": o.folds = max(2, Int(value()) ?? 3)
            case "--no-classifier": o.classifier = false
            case "--no-augmentation": o.augmentation = false
            case "--serial": o.serial = true
            case "--report": o.reportOnly = true
            case "--backbone": o.backbone = URL(fileURLWithPath: value())
            case "--patch-size": o.patchSize = Int(value()) ?? 224
            case "--only-patch": o.onlyPatch = true; o.classifier = false
            default: print("Unbekannte Option: \(key)")
            }
        }
        return o
    }
}

// MARK: - Hilfsfunktionen

func log(_ text: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    print("[\(stamp)] \(text)")
    fflush(stdout)
}

func loadImage(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func pngFiles(in dir: URL) -> [URL] {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension.lowercased() == "png" }.sorted { $0.path < $1.path }
}

/// Fläche unter der ROC-Kurve (Mann-Whitney): Wahrscheinlichkeit, dass ein Fehlerteil
/// einen höheren Wert bekommt als ein Gutteil. 1,0 = perfekte Trennung, 0,5 = Zufall.
func auroc(defect: [Double], good: [Double]) -> Double {
    guard !defect.isEmpty, !good.isEmpty else { return .nan }
    var wins = 0.0
    for d in defect {
        for g in good {
            if d > g { wins += 1 } else if d == g { wins += 0.5 }
        }
    }
    return wins / Double(defect.count * good.count)
}

/// Gleichmäßig verteilte Auswahl (reproduzierbar, ohne Zufall).
func evenlySpaced<T>(_ items: [T], count: Int) -> [T] {
    guard count > 0, count < items.count else { return items }
    return (0..<count).map { items[$0 * items.count / count] }
}

/// Merkmalsvektoren parallel berechnen.
func printSets(for urls: [URL], serial: Bool) throws -> [PrintSet] {
    if serial {
        return try urls.map { url in
            try autoreleasepool {
                guard let image = loadImage(url) else { throw AppError(message: "Bild nicht lesbar: \(url.path)") }
                return try FeaturePrinter.makeSet(image)
            }
        }
    }
    var results = [PrintSet?](repeating: nil, count: urls.count)
    var firstError: Error?
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: urls.count) { i in
        autoreleasepool {
        do {
            guard let image = loadImage(urls[i]) else {
                throw AppError(message: "Bild nicht lesbar: \(urls[i].path)")
            }
            let set = try FeaturePrinter.makeSet(image)
            lock.lock(); results[i] = set; lock.unlock()
        } catch {
            lock.lock(); if firstError == nil { firstError = error }; lock.unlock()
        }
        }
    }
    if let firstError { throw firstError }
    return results.map { $0! }
}

// MARK: - Ergebnisse

struct AnomalyResult: Codable {
    let shots: Int
    let auroc: Double
    /// Genauigkeit mit der Standard-Schwelle der App (nur iO angelernt, Toleranz 1,2).
    let accuracyDefaultThreshold: Double
}

struct ClassifierResult: Codable {
    let folds: Int
    let auroc: Double
    let accuracy: Double
    let validationAccuracyMean: Double?
}

struct CategoryResult: Codable {
    let category: String
    let trainGood: Int
    let testGood: Int
    let testDefect: Int
    var anomaly: [AnomalyResult] = []
    var classifier: ClassifierResult?
    var seconds: Double = 0
    /// „Anomalie fein“ (Bildnetz je Bildstelle), je Anzahl iO-Trainingsbilder.
    var patch: [AnomalyResult]? = nil
    /// Schwellenregeln für reines iO-Anlernen, je Anzahl iO-Trainingsbilder.
    var rules: [RuleResult]? = nil
    var patchSize: Int? = nil
}

// MARK: - Anomalie

func runAnomaly(trainPrints: [PrintSet], testPrints: [PrintSet], testIsDefect: [Bool], shots: Int) throws -> AnomalyResult {
    let selected = shots == 0 ? trainPrints : evenlySpaced(trainPrints, count: shots)
    let calibration = try AnomalyEngine.calibrate(io: selected, nio: [], tolerance: 1.2)
    var good: [Double] = []
    var defect: [Double] = []
    var correct = 0
    for (i, query) in testPrints.enumerated() {
        let result = try AnomalyEngine.classify(query, calibration: calibration)
        if testIsDefect[i] { defect.append(result.score) } else { good.append(result.score) }
        if (result.verdict == .nio) == testIsDefect[i] { correct += 1 }
    }
    return AnomalyResult(shots: selected.count,
                         auroc: auroc(defect: defect, good: good),
                         accuracyDefaultThreshold: Double(correct) / Double(testPrints.count))
}

// MARK: - Anomalie fein

func patchFeatures(for urls: [URL], net: PatchNet, size: Int) throws -> [PatchFeatures] {
    try urls.map { url in
        try autoreleasepool {
            guard let image = loadImage(url) else { throw AppError(message: "Bild nicht lesbar: \(url.path)") }
            return try net.features(image, size: size)
        }
    }
}

func runPatch(train: [PatchFeatures], test: [PatchFeatures], testIsDefect: [Bool], shots: Int, size: Int) throws -> AnomalyResult {
    let selected = shots == 0 ? train : evenlySpaced(train, count: shots)
    let calibration = try PatchEngine.calibrate(io: selected, nio: [], tolerance: 1.2, size: size)
    var scores = [Double](repeating: 0, count: test.count)
    var verdicts = [Verdict](repeating: .io, count: test.count)
    scores.withUnsafeMutableBufferPointer { s in
        verdicts.withUnsafeMutableBufferPointer { v in
            DispatchQueue.concurrentPerform(iterations: test.count) { i in
                let r = PatchEngine.classify(test[i], calibration: calibration)
                s[i] = r.score
                v[i] = r.verdict
            }
        }
    }
    var good: [Double] = []
    var defect: [Double] = []
    var correct = 0
    for i in test.indices {
        if testIsDefect[i] { defect.append(scores[i]) } else { good.append(scores[i]) }
        if (verdicts[i] == .nio) == testIsDefect[i] { correct += 1 }
    }
    return AnomalyResult(shots: selected.count, auroc: auroc(defect: defect, good: good),
                         accuracyDefaultThreshold: Double(correct) / Double(test.count))
}

// MARK: - Schwellenregeln (nur iO angelernt)

struct RuleResult: Codable {
    let shots: Int
    let rule: String
    /// Anteil der Gutteile, die fälschlich niO werden.
    let falseReject: Double
    /// Anteil der Fehlerteile, die erkannt werden.
    let detection: Double
    var balanced: Double { (1 - falseReject + detection) / 2 }
}

/// Vergleicht Schwellenregeln auf denselben Abweichungskarten.
func runRules(train: [PatchFeatures], test: [PatchFeatures], testIsDefect: [Bool], shots: Int) -> [RuleResult] {
    let selected = shots == 0 ? train : evenlySpaced(train, count: shots)
    let grid = selected[0].grid
    let cells = grid * grid
    let bank = PatchBank(selected, budget: PatchEngine.defaultBudget)
    let ioMaps = PatchEngine.looMaps(selected, bank: bank)
    let testMaps = PatchEngine.maps(test, bank: bank)
    let ioMax = ioMaps.map { Double($0.max() ?? 0) }
    let testMax = testMaps.map { Double($0.max() ?? 0) }
    let allIO = ioMaps.flatMap { $0 }

    func evaluate(_ name: String, _ isNIO: (Int) -> Bool) -> RuleResult {
        var fr = 0, good = 0, det = 0, bad = 0
        for i in test.indices {
            let n = isNIO(i)
            if testIsDefect[i] { bad += 1; if n { det += 1 } } else { good += 1; if n { fr += 1 } }
        }
        return RuleResult(shots: selected.count, rule: name,
                          falseReject: good > 0 ? Double(fr) / Double(good) : .nan,
                          detection: bad > 0 ? Double(det) / Double(bad) : .nan)
    }

    var out: [RuleResult] = []
    // A: größtes iO-Bild × Toleranz (bisher)
    let top = ioMax.max() ?? 0
    for t in [1.0, 1.1, 1.2, 1.5] {
        out.append(evaluate(String(format: "A max×%.1f", t)) { testMax[$0] > top * t })
    }
    // B: Median + k × robuste Streuung der iO-Bildwerte
    let sortedMax = ioMax.sorted()
    let med = sortedMax[sortedMax.count / 2]
    let mad = (ioMax.map { abs($0 - med) }.sorted())[ioMax.count / 2] * 1.4826
    for k in [2.0, 3.0, 4.0, 6.0] {
        out.append(evaluate(String(format: "B med+%.0fσ", k)) { testMax[$0] > med + k * max(mad, 1e-6) })
    }
    // C: Stellen-Schwelle aus allen iO-Stellen (Quantil × Faktor) plus Mindestfläche
    for q in [0.999, 0.9999] {
        let pq = Double(PatchEngine.quantile(allIO, q))
        for f in [1.0, 1.1, 1.2] {
            let pt = Float(pq * f)
            let ioBlob = ioMaps.map { PatchEngine.largestBlob($0, grid: grid, threshold: pt) }.max() ?? 0
            let testBlob = testMaps.map { PatchEngine.largestBlob($0, grid: grid, threshold: pt) }
            for a in [0.0005, 0.002, 0.005, 0.01] {
                let minCells = max(1, Int((a * Double(cells)).rounded()))
                out.append(evaluate(String(format: "C q%.4f×%.1f A%.2f%%", q, f, a * 100)) { testBlob[$0] >= minCells })
            }
            out.append(evaluate(String(format: "C q%.4f×%.1f A=auto", q, f)) { testBlob[$0] > ioBlob })
        }
    }
    return out
}

// MARK: - Klassifizierung

/// Kreuzvalidierung: Die Testbilder werden in k Teile geteilt (getrennt nach iO/niO).
/// Trainiert wird mit 20 iO-Trainingsbildern plus den Testbildern der übrigen Teile,
/// geprüft auf dem zurückgehaltenen Teil. Dafür braucht das Training echte Fehlerbilder.
func runClassifier(trainGood: [URL], testURLs: [URL], testIsDefect: [Bool], folds: Int,
                   augmentation: MLImageClassifier.ImageAugmentationOptions, workDir: URL) async throws -> ClassifierResult {
    let goodIdx = testURLs.indices.filter { !testIsDefect[$0] }
    let defectIdx = testURLs.indices.filter { testIsDefect[$0] }
    func fold(of index: Int) -> Int {
        if let p = goodIdx.firstIndex(of: index) { return p % folds }
        return (defectIdx.firstIndex(of: index) ?? 0) % folds
    }
    let baseGood = evenlySpaced(trainGood, count: 20)

    var good: [Double] = []
    var defect: [Double] = []
    var correct = 0
    var validations: [Double] = []

    for f in 0..<folds {
        let trainIdx = testURLs.indices.filter { fold(of: $0) != f }
        let testIdx = testURLs.indices.filter { fold(of: $0) == f }
        let files: [String: [URL]] = [
            Verdict.io.rawValue: baseGood + trainIdx.filter { !testIsDefect[$0] }.map { testURLs[$0] },
            Verdict.nio.rawValue: trainIdx.filter { testIsDefect[$0] }.map { testURLs[$0] },
        ]
        let raw = workDir.appendingPathComponent("fold\(f).mlmodel")
        let trained = try await ClassifierEngine.train(files: files, augmentation: augmentation, rawURL: raw)
        if let v = trained.validationAccuracy { validations.append(v) }

        for i in testIdx {
            guard let image = loadImage(testURLs[i]) else { continue }
            let result = try ClassifierEngine.classify(image, model: trained.model)
            if testIsDefect[i] { defect.append(result.score) } else { good.append(result.score) }
            if (result.verdict == .nio) == testIsDefect[i] { correct += 1 }
        }
        try? FileManager.default.removeItem(at: trained.compiledURL)
        log("  Klassifizierung Teil \(f + 1)/\(folds) fertig")
    }
    return ClassifierResult(
        folds: folds,
        auroc: auroc(defect: defect, good: good),
        accuracy: Double(correct) / Double(good.count + defect.count),
        validationAccuracyMean: validations.isEmpty ? nil : validations.reduce(0, +) / Double(validations.count)
    )
}

// MARK: - Bericht

func percent(_ v: Double?) -> String {
    guard let v, v.isFinite else { return "–" }
    return String(format: "%.1f %%", v * 100)
}

func markdown(_ results: [CategoryResult], options: Options, augmentationNames: [String], totalSeconds: Double) -> String {
    let shotLabels = options.shots.map { $0 == 0 ? "alle" : "\($0)" }
    var md = "# Vergleichstest MVTec AD\n\n"
    md += "Erstellt am \(ISO8601DateFormatter().string(from: Date())), Laufzeit \(Int(totalSeconds / 60)) min.\n\n"
    md += "**Kennzahl:** Bild-AUROC, also die Wahrscheinlichkeit, dass ein Fehlerteil einen höheren Fehlerwert bekommt als ein Gutteil (100 % = perfekt, 50 % = Zufall). Das ist die Standardkennzahl, mit der auch PatchCore bewertet wird.\n\n"
    var header = "| Kategorie | iO-Train | Test iO/niO |"
    var line = "|---|---:|---:|"
    for s in shotLabels {
        header += " Anomalie AUROC (\(s) iO) | Anomalie Genauigkeit (\(s) iO) |"
        line += "---:|---:|"
    }
    if options.classifier {
        header += " Klassifizierung AUROC | Klassifizierung Genauigkeit |"
        line += "---:|---:|"
    }
    let hasPatch = results.contains { $0.patch != nil }
    if hasPatch {
        for s in shotLabels {
            header += " Anomalie fein AUROC (\(s) iO) | Anomalie fein Genauigkeit (\(s) iO) |"
            line += "---:|---:|"
        }
    }
    md += header + "\n" + line + "\n"

    for r in results {
        var row = "| \(r.category) | \(r.trainGood) | \(r.testGood)/\(r.testDefect) |"
        for k in options.shots.indices {
            let a = r.anomaly.indices.contains(k) ? r.anomaly[k] : nil
            row += " \(percent(a?.auroc)) | \(percent(a?.accuracyDefaultThreshold)) |"
        }
        if options.classifier { row += " \(percent(r.classifier?.auroc)) | \(percent(r.classifier?.accuracy)) |" }
        if hasPatch {
            for k in options.shots.indices {
                let a = r.patch.flatMap { $0.indices.contains(k) ? $0[k] : nil }
                row += " \(percent(a?.auroc)) | \(percent(a?.accuracyDefaultThreshold)) |"
            }
        }
        md += row + "\n"
    }

    func mean(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
    var avg = "| **Mittelwert** | | |"
    for k in options.shots.indices {
        avg += " **\(percent(mean(results.compactMap { $0.anomaly.indices.contains(k) ? $0.anomaly[k].auroc : nil })))** |"
        avg += " \(percent(mean(results.compactMap { $0.anomaly.indices.contains(k) ? $0.anomaly[k].accuracyDefaultThreshold : nil }))) |"
    }
    if options.classifier {
        avg += " **\(percent(mean(results.compactMap { $0.classifier?.auroc })))** |"
        avg += " \(percent(mean(results.compactMap { $0.classifier?.accuracy }))) |"
    }
    if hasPatch {
        for k in options.shots.indices {
            let values = results.compactMap { r in r.patch.flatMap { $0.indices.contains(k) ? $0[k] : nil } }
            avg += " **\(percent(mean(values.map(\.auroc))))** |"
            avg += " \(percent(mean(values.map(\.accuracyDefaultThreshold)))) |"
        }
    }
    md += avg + "\n\n"

    let ruleResults = results.compactMap { $0.rules }
    if !ruleResults.isEmpty {
        md += "## Schwellenregeln bei reinem iO-Anlernen (Anomalie fein)\n\n"
        md += "Mittel über alle Kategorien. Ausgewogene Genauigkeit = (Gutteile richtig + Fehler erkannt) / 2.\n\n"
        md += "| iO-Bilder | Regel | Gutteile fälschlich niO | Fehler erkannt | ausgewogen |\n|---|---|---:|---:|---:|\n"
        let perShot = max(1, ruleResults[0].count / max(options.shots.count, 1))
        for (idx, r0) in ruleResults[0].enumerated() {
            let same = ruleResults.compactMap { $0.indices.contains(idx) ? $0[idx] : nil }
            let fr = mean(same.map(\.falseReject)) ?? .nan
            let de = mean(same.map(\.detection)) ?? .nan
            let shot = options.shots[min(idx / perShot, options.shots.count - 1)]
            md += "| \(shot == 0 ? "alle" : "\(shot)") | \(r0.rule) | \(percent(fr)) | \(percent(de)) | \(percent((1 - fr + de) / 2)) |\n"
        }
        md += "\n"
    }
    md += "**Referenz PatchCore** (WideResNet-50, ganzer Trainingssatz, offizielles Repository amazon-science/patchcore-inspection): Bild-AUROC im Mittel **99,2 %**, Ensemble 99,6 %.\n\n"
    md += "**Hinweise zum Vergleich:**\n"
    md += "- *Anomalie* lernt nur aus iO-Bildern, genau wie PatchCore, und ist deshalb direkt vergleichbar. „Genauigkeit“ nutzt die Standard-Schwelle der App ohne niO-Teile (größte iO-Abweichung × 1,2).\n"
    md += "- *Klassifizierung* braucht Fehlerbilder im Training. Gemessen wird per \(options.folds)-facher Kreuzvalidierung auf den Testbildern: 20 iO-Trainingsbilder plus die übrigen Testteile, geprüft auf dem zurückgehaltenen Teil. Weil dieselben Fehlerarten im Training vorkommen, ist das Ergebnis nicht direkt mit PatchCore vergleichbar. Augmentation: \(augmentationNames.isEmpty ? "keine" : augmentationNames.joined(separator: ", ")).\n"
    md += "- Bewertet wird das ganze Bild ohne ROI. Gerechnet wurde auf einem Cloud-Mac. Auf dem iPhone können die Werte leicht abweichen.\n"
    md += "- Datensatz: MVTec AD (Bergmann et al.), CC BY-NC-SA 4.0, nur nicht-kommerzielle Nutzung.\n"
    return md
}

// MARK: - Ablauf

@main
struct Benchmark {
    static func main() async {
        let options = Options.parse()
        let start = Date()
        try? FileManager.default.createDirectory(at: options.out, withIntermediateDirectories: true)
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("pruefkamera-benchmark")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        var augmentation: MLImageClassifier.ImageAugmentationOptions = []
        var augmentationNames: [String] = []
        if options.augmentation {
            augmentation = [.exposure, .blur, .noise, .crop, .rotation]
            augmentationNames = ["Helligkeit", "Unschärfe", "Rauschen", "Ausschnitt", "Drehung"]
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        if options.reportOnly {
            var results: [CategoryResult] = []
            for category in options.categories {
                let url = options.out.appendingPathComponent("ergebnis-\(category).json")
                if let data = try? Data(contentsOf: url),
                   let r = try? JSONDecoder().decode(CategoryResult.self, from: data) {
                    results.append(r)
                } else {
                    log("\(category): kein Ergebnis vorhanden")
                }
            }
            let total = results.reduce(0) { $0 + $1.seconds }
            let md = markdown(results, options: options, augmentationNames: augmentationNames, totalSeconds: total)
            try? md.write(to: options.out.appendingPathComponent("ergebnis.md"), atomically: true, encoding: .utf8)
            print(md)
            return
        }

        var patchNet: PatchNet?
        if let backbone = options.backbone {
            do {
                let compiled = backbone.pathExtension == "mlmodelc" ? backbone : try PatchNet.compile(backbone)
                patchNet = try PatchNet(compiledURL: compiled)
                log("Bildnetz geladen (\(options.patchSize) px → \(PatchNet.grid(forSize: options.patchSize)) × \(PatchNet.grid(forSize: options.patchSize)) Stellen)")
            } catch {
                log("Bildnetz konnte nicht geladen werden: \(error.localizedDescription)")
            }
        }

        var results: [CategoryResult] = []
        for category in options.categories {
            let catStart = Date()
            let base = options.data.appendingPathComponent(category)
            let trainGood = pngFiles(in: base.appendingPathComponent("train/good"))
            let testRoot = base.appendingPathComponent("test")
            let defectTypes = ((try? FileManager.default.contentsOfDirectory(atPath: testRoot.path)) ?? []).sorted()
            var testURLs: [URL] = []
            var testIsDefect: [Bool] = []
            for type in defectTypes {
                for url in pngFiles(in: testRoot.appendingPathComponent(type)) {
                    testURLs.append(url)
                    testIsDefect.append(type != "good")
                }
            }
            guard !trainGood.isEmpty, !testURLs.isEmpty else {
                log("\(category): keine Bilder gefunden, übersprungen")
                continue
            }
            log("\(category): \(trainGood.count) Trainingsbilder, \(testURLs.count) Testbilder")

            var result = CategoryResult(category: category, trainGood: trainGood.count,
                                        testGood: testIsDefect.filter { !$0 }.count,
                                        testDefect: testIsDefect.filter { $0 }.count)
            do {
                if let patchNet {
                    let t0 = Date()
                    let train = try patchFeatures(for: trainGood, net: patchNet, size: options.patchSize)
                    let test = try patchFeatures(for: testURLs, net: patchNet, size: options.patchSize)
                    let perImage = Date().timeIntervalSince(t0) / Double(trainGood.count + testURLs.count) * 1000
                    log(String(format: "  Bildnetz-Merkmale berechnet (%.0f ms je Bild)", perImage))
                    var patchResults: [AnomalyResult] = []
                    for shots in options.shots {
                        let a = try runPatch(train: train, test: test, testIsDefect: testIsDefect, shots: shots, size: options.patchSize)
                        patchResults.append(a)
                        log("  Anomalie fein (\(a.shots) iO): AUROC \(percent(a.auroc)), Genauigkeit \(percent(a.accuracyDefaultThreshold))")
                    }
                    result.patch = patchResults
                    result.patchSize = options.patchSize
                    var rules: [RuleResult] = []
                    for shots in options.shots {
                        let r = runRules(train: train, test: test, testIsDefect: testIsDefect, shots: shots)
                        rules += r
                        let best = r.max { $0.balanced < $1.balanced }!
                        log("  Regeln (\(r[0].shots) iO): beste \(best.rule) · Gutteile fälschlich niO \(percent(best.falseReject)) · Fehler erkannt \(percent(best.detection))")
                    }
                    result.rules = rules
                }
                if options.onlyPatch {
                    throw SkipRest()
                }
                let trainPrints = try printSets(for: trainGood, serial: options.serial)
                let testPrints = try printSets(for: testURLs, serial: options.serial)
                log("  Merkmale berechnet")
                for shots in options.shots {
                    let a = try runAnomaly(trainPrints: trainPrints, testPrints: testPrints,
                                           testIsDefect: testIsDefect, shots: shots)
                    result.anomaly.append(a)
                    log("  Anomalie (\(a.shots) iO): AUROC \(percent(a.auroc)), Genauigkeit \(percent(a.accuracyDefaultThreshold))")
                }
                if options.classifier {
                    let c = try await runClassifier(trainGood: trainGood, testURLs: testURLs, testIsDefect: testIsDefect,
                                                    folds: options.folds, augmentation: augmentation, workDir: workDir)
                    result.classifier = c
                    log("  Klassifizierung: AUROC \(percent(c.auroc)), Genauigkeit \(percent(c.accuracy))")
                }
            } catch is SkipRest {
                // nur „Anomalie fein“ gewünscht
            } catch {
                log("  Fehler: \(error.localizedDescription)")
            }
            result.seconds = Date().timeIntervalSince(catStart)
            results.append(result)
            if let json = try? encoder.encode(result) {
                try? json.write(to: options.out.appendingPathComponent("ergebnis-\(category).json"))
            }

            // Zwischenstand nach jeder Kategorie schreiben.
            let total = Date().timeIntervalSince(start)
            let md = markdown(results, options: options, augmentationNames: augmentationNames, totalSeconds: total)
            try? md.write(to: options.out.appendingPathComponent("ergebnis.md"), atomically: true, encoding: .utf8)
            if let json = try? encoder.encode(results) {
                try? json.write(to: options.out.appendingPathComponent("ergebnis.json"))
            }
        }
        log("Fertig in \(Int(Date().timeIntervalSince(start) / 60)) min")
        if let md = try? String(contentsOf: options.out.appendingPathComponent("ergebnis.md"), encoding: .utf8) {
            print(md)
        }
    }
}

struct SkipRest: Error {}
