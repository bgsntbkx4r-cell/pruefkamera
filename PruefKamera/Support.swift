import Foundation
import SwiftUI
import UIKit

extension Verdict {
    var color: Color { self == .io ? .green : .red }
}

/// Einstellungen, gespeichert in UserDefaults. Die Views nutzen dieselben Schlüssel über @AppStorage.
enum AppSettings {
    enum Key {
        static let fifoMax = "fifoMax"
        static let saveImages = "saveImages"
        static let torchOn = "torchOn"
        static let torchLevel = "torchLevel"
        static let tolerance = "toleranceV2"
        static let triggerInterval = "triggerInterval"
        static let tool = "tool"
        static let minIOConfidence = "minIOConfidence"
        static let camera = "camera"
        static let showHeatmap = "showHeatmap"
        static let unknownCheck = "unknownCheck"
        static let unknownTolerance = "unknownTolerance"
        static let zoom = "zoom"
        static let manualFocus = "manualFocus"
        static let lensPosition = "lensPosition"
        static let patchSize = "patchSize"
        static let patchAreaRule = "patchAreaRule"
        static let patchFactor = "patchFactor"
        static let patchMinArea = "patchMinArea"
        static let llmServer = "llmServer"
        static let llmModel = "llmModel"
        static let llmSystem = "llmSystem"
        static let llmPrompt = "llmPrompt"
        static let llmExamples = "llmExamples"
        static let llmExampleCount = "llmExampleCount"
        static let llmImageSize = "llmImageSize"
        static let llmTimeout = "llmTimeout"
        static let llmMode = "llmMode"
        static let llmQuestion = "llmQuestion"
        static let llmYesMeans = "llmYesMeans"
        static let llmPart = "llmPart"
        static let exposureLocked = "exposureLocked"
        /// Werte der Fixierung (Belichtungszeit, ISO, Weißabgleich, Fokus) und die Kamera, zu der sie gehören.
        static let exposureValues = "exposureValues"
        static let showOverlay = "showOverlay"
    }

    /// Einstellungen, die zu einem Prüfprogramm gehören (alles außer der Serveradresse des PCs).
    static var programKeys: [String] {
        [Key.fifoMax, Key.saveImages, Key.torchOn, Key.torchLevel, Key.tolerance, Key.triggerInterval, Key.tool,
         Key.minIOConfidence, Key.camera, Key.showHeatmap, Key.unknownCheck, Key.unknownTolerance, Key.zoom,
         Key.manualFocus, Key.lensPosition, Key.patchSize, Key.patchAreaRule, Key.patchFactor, Key.patchMinArea,
         Key.llmModel, Key.llmSystem, Key.llmPrompt, Key.llmExamples, Key.llmExampleCount, Key.llmImageSize,
         Key.llmTimeout, Key.llmMode, Key.llmQuestion, Key.llmYesMeans, Key.llmPart,
         Key.exposureLocked, Key.exposureValues, Key.showOverlay, "roiConfig", "stats"]
            + Augmentation.allCases.map(\.settingsKey)
    }

    static func registerDefaults() {
        var augmentationDefaults: [String: Any] = [:]
        for augmentation in Augmentation.allCases {
            augmentationDefaults[augmentation.settingsKey] = augmentation.defaultOn
        }
        UserDefaults.standard.register(defaults: augmentationDefaults)
        UserDefaults.standard.register(defaults: [
            Key.fifoMax: 200,
            Key.saveImages: true,
            Key.torchOn: false,
            Key.torchLevel: 0.5,
            Key.tolerance: 1.2,
            Key.triggerInterval: 1.0,
            Key.tool: InspectionTool.anomaly.rawValue,
            Key.minIOConfidence: 0.5,
            Key.camera: CameraChoice.wide.rawValue,
            Key.unknownCheck: true,
            Key.unknownTolerance: 1.5,
            Key.zoom: 1.0,
            Key.manualFocus: false,
            Key.lensPosition: 0.5,
            Key.patchSize: 448,
            Key.patchAreaRule: true,
            Key.patchFactor: 1.1,
            Key.patchMinArea: 0.002,
            Key.llmServer: "",
            Key.llmModel: "qwen2.5-vl-7b-instruct",
            Key.llmSystem: LLMClient.defaultSystem,
            Key.llmPrompt: LLMClient.defaultPrompt,
            Key.llmExamples: false,
            Key.llmExampleCount: 1,
            Key.llmImageSize: 768,
            Key.llmTimeout: 15.0,
            Key.llmMode: LLMClient.Mode.question.rawValue,
            Key.llmQuestion: LLMClient.defaultQuestion,
            Key.llmYesMeans: Verdict.nio.rawValue,
            Key.llmPart: "",
        ])
    }

    static var fifoMax: Int { max(1, UserDefaults.standard.integer(forKey: Key.fifoMax)) }
    static var saveImages: Bool { UserDefaults.standard.bool(forKey: Key.saveImages) }
    static var torchOn: Bool { UserDefaults.standard.bool(forKey: Key.torchOn) }
    static var torchLevel: Double { UserDefaults.standard.double(forKey: Key.torchLevel) }
    static var tolerance: Double { UserDefaults.standard.double(forKey: Key.tolerance) }
    /// iO nur, wenn die Sicherheit für iO mindestens diesen Wert hat (0,5 … 0,99).
    static var minIOConfidence: Double { min(max(UserDefaults.standard.double(forKey: Key.minIOConfidence), 0.5), 0.99) }
    static var unknownCheck: Bool { UserDefaults.standard.bool(forKey: Key.unknownCheck) }
    static var unknownTolerance: Double { max(1, UserDefaults.standard.double(forKey: Key.unknownTolerance)) }
    static var camera: CameraChoice {
        CameraChoice(rawValue: UserDefaults.standard.string(forKey: Key.camera) ?? "") ?? .wide
    }
    static var zoom: Double { max(1, UserDefaults.standard.double(forKey: Key.zoom)) }
    static var manualFocus: Bool { UserDefaults.standard.bool(forKey: Key.manualFocus) }
    static var lensPosition: Double { UserDefaults.standard.double(forKey: Key.lensPosition) }
    static var tool: InspectionTool {
        InspectionTool(rawValue: UserDefaults.standard.string(forKey: Key.tool) ?? "") ?? .anomaly
    }
    /// Eingangsgröße des Bildnetzes für „Anomalie fein“ (224 … 800 → Heatmap 28 × 28 … 100 × 100).
    static var patchSize: Int {
        let v = UserDefaults.standard.integer(forKey: Key.patchSize)
        return PatchNet.sizes.contains(v) ? v : 448
    }
    /// „Anomalie fein“ ohne niO-Teile: Flächen-Regel (Stellen-Schwelle aus allen iO-Stellen + Mindestfläche).
    static var patchAreaRule: Bool { UserDefaults.standard.bool(forKey: Key.patchAreaRule) }
    /// Faktor auf die Stellen-Schwelle der Flächen-Regel (größer = weniger empfindlich).
    static var patchFactor: Double { min(max(UserDefaults.standard.double(forKey: Key.patchFactor), 0.8), 3) }
    /// Mindestfläche der Flächen-Regel als Anteil der ROI.
    static var patchMinArea: Double { min(max(UserDefaults.standard.double(forKey: Key.patchMinArea), 0.0002), 0.05) }
    static var llmServer: String { UserDefaults.standard.string(forKey: Key.llmServer) ?? "" }
    static var llmModel: String { UserDefaults.standard.string(forKey: Key.llmModel) ?? "" }
    static var llmSystem: String { UserDefaults.standard.string(forKey: Key.llmSystem) ?? LLMClient.defaultSystem }
    static var llmPrompt: String { UserDefaults.standard.string(forKey: Key.llmPrompt) ?? LLMClient.defaultPrompt }
    static var llmExamples: Bool { UserDefaults.standard.bool(forKey: Key.llmExamples) }
    static var llmExampleCount: Int { min(max(UserDefaults.standard.integer(forKey: Key.llmExampleCount), 1), 3) }
    static var llmImageSize: Int { max(256, UserDefaults.standard.integer(forKey: Key.llmImageSize)) }
    static var llmTimeout: Double { max(3, UserDefaults.standard.double(forKey: Key.llmTimeout)) }
    static var llmMode: LLMClient.Mode {
        LLMClient.Mode(rawValue: UserDefaults.standard.string(forKey: Key.llmMode) ?? "") ?? .question
    }
    static var llmQuestion: String { UserDefaults.standard.string(forKey: Key.llmQuestion) ?? LLMClient.defaultQuestion }
    static var llmPart: String { UserDefaults.standard.string(forKey: Key.llmPart) ?? "" }
    static var llmYesMeans: Verdict { Verdict(rawValue: UserDefaults.standard.string(forKey: Key.llmYesMeans) ?? "") ?? .nio }
    static var exposureLocked: Bool { UserDefaults.standard.bool(forKey: Key.exposureLocked) }
    static var triggerInterval: Double { max(0.5, UserDefaults.standard.double(forKey: Key.triggerInterval)) }
}

/// Ordner im App-Speicher.
enum Storage {
    static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }

    /// Legt den Ordner wieder an, falls er (z. B. beim Programmwechsel) weggeräumt wurde.
    static func ensure(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func directory(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// JPEG-Erzeugung, optional verkleinert (für Vorschaubilder).
enum JPEG {
    static func data(from image: CGImage, maxSide: CGFloat? = nil, quality: CGFloat = 0.85) -> Data? {
        let uiImage = UIImage(cgImage: image)
        guard let maxSide else { return uiImage.jpegData(compressionQuality: quality) }

        let scale = min(1, maxSide / max(uiImage.size.width, uiImage.size.height))
        let size = CGSize(width: uiImage.size.width * scale, height: uiImage.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: quality)
    }
}
