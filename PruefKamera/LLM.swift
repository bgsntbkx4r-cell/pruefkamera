import Foundation
import SwiftUI
import UIKit

// Werkzeug „KI-Sprachmodell“: Das ROI-Bild geht mit einer Prüfanweisung an ein Bild-Sprachmodell
// auf dem PC (LM Studio, OpenAI-kompatible Schnittstelle). Die Antwort kommt in festem JSON-Format.

/// Antwort des Sprachmodells.
struct LLMVerdict {
    let verdict: Verdict
    let confidence: Double
    let reason: String
    /// Rohtext der Antwort (für Historie und Fehlersuche).
    let raw: String
}

/// Ein Beispielbild für die Variante „mit Beispielbildern“.
struct LLMExample {
    let label: Verdict
    let jpeg: Data
}

enum LLMClient {
    static let defaultSystem = """
    Du bist die Prüfkamera einer Fertigungslinie. Jedes Bild zeigt ein Prüfteil von oben. \
    Bewerte es streng nach der Prüfanweisung als iO (in Ordnung) oder niO (nicht in Ordnung). \
    Ist das Teil nicht zu erkennen oder fehlt es, ist das Ergebnis niO.
    """

    static let defaultPrompt = "Prüfe das Teil. Ist es in Ordnung?"

    private static let formatHint = """
    Antworte ausschließlich mit JSON in der Form \
    {"ergebnis": "iO" oder "niO", "sicherheit": Zahl von 0 bis 1, "begruendung": "kurzer Satz auf Deutsch"}.
    """

    private static let schema: [String: Any] = [
        "type": "json_schema",
        "json_schema": [
            "name": "pruefergebnis",
            "strict": true,
            "schema": [
                "type": "object",
                "properties": [
                    "ergebnis": ["type": "string", "enum": ["iO", "niO"]],
                    "sicherheit": ["type": "number"],
                    "begruendung": ["type": "string"],
                ],
                "required": ["ergebnis", "sicherheit", "begruendung"],
                "additionalProperties": false,
            ] as [String: Any],
        ] as [String: Any],
    ]

    /// Basisadresse ohne abschließenden Schrägstrich, mit http:// davor.
    static func baseURL(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s.removeLast(3) }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "http://" + s }
        return URL(string: s)
    }

    static func jpeg(_ image: CGImage, maxSide: CGFloat) -> Data? {
        JPEG.data(from: image, maxSide: maxSide, quality: 0.85)
    }

    private static func imagePart(_ jpeg: Data) -> [String: Any] {
        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]
    }

    /// Prüft ein Bild. `examples` leer = Variante „nur Anweisung“.
    static func inspect(image: Data, server: String, model: String, system: String, prompt: String,
                        examples: [LLMExample], timeout: Double) async throws -> LLMVerdict {
        guard let base = baseURL(server) else { throw AppError(message: "Serveradresse ungültig.") }

        var content: [[String: Any]] = []
        if !examples.isEmpty {
            content.append(["type": "text", "text": "Beispiele für die Bewertung:"])
            for (i, example) in examples.enumerated() {
                content.append(["type": "text", "text": "Beispiel \(i + 1): \(example.label.rawValue)"])
                content.append(imagePart(example.jpeg))
            }
            content.append(["type": "text", "text": "Jetzt das zu prüfende Teil:"])
        }
        content.append(["type": "text", "text": prompt])
        content.append(imagePart(image))

        var body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": 300,
            "stream": false,
            "messages": [
                ["role": "system", "content": system + "\n\n" + formatHint],
                ["role": "user", "content": content],
            ],
            "response_format": schema,
        ]

        var (status, data) = try await post(base.appendingPathComponent("v1/chat/completions"), body: body, timeout: timeout)
        if status >= 400 && status < 500 {
            // Ältere Server kennen kein JSON-Schema: ohne erneut versuchen, das Format steht auch im Text.
            body["response_format"] = nil
            (status, data) = try await post(base.appendingPathComponent("v1/chat/completions"), body: body, timeout: timeout)
        }
        guard status < 300 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw AppError(message: "KI-Server antwortet mit Fehler \(status): \(text.prefix(200))")
        }
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let text = message["content"] as? String
        else { throw AppError(message: "Antwort des KI-Servers nicht lesbar.") }
        return try parse(text)
    }

    /// Liest das JSON aus der Antwort, auch wenn das Modell Text darum herum schreibt.
    static func parse(_ text: String) throws -> LLMVerdict {
        var candidate = text
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            candidate = String(text[start...end])
        }
        if let data = candidate.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let e = (obj["ergebnis"] as? String ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            let verdict: Verdict = e.hasPrefix("io") ? .io : .nio
            var conf = (obj["sicherheit"] as? Double) ?? (obj["sicherheit"] as? NSNumber)?.doubleValue ?? 0.5
            if conf > 1 { conf /= 100 }  // falls in Prozent angegeben
            let reason = obj["begruendung"] as? String ?? ""
            return LLMVerdict(verdict: verdict, confidence: min(max(conf, 0), 1), reason: reason, raw: text)
        }
        // Notfalls: Klartext auswerten.
        let lower = text.lowercased()
        if lower.contains("nio") || lower.contains("nicht in ordnung") {
            return LLMVerdict(verdict: .nio, confidence: 0.5, reason: String(text.prefix(200)), raw: text)
        }
        if lower.contains("io") {
            return LLMVerdict(verdict: .io, confidence: 0.5, reason: String(text.prefix(200)), raw: text)
        }
        throw AppError(message: "KI-Antwort enthält kein Ergebnis: \(text.prefix(120))")
    }

    /// Liste der geladenen Modelle (GET /v1/models).
    static func models(server: String, timeout: Double = 5) async throws -> [String] {
        guard let base = baseURL(server) else { throw AppError(message: "Serveradresse ungültig.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/models"))
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status < 300,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]]
        else { throw AppError(message: "Server erreichbar, aber keine Modellliste (Status \(status)).") }
        return list.compactMap { $0["id"] as? String }
    }

    private static func post(_ url: URL, body: [String: Any], timeout: Double) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let error as URLError where error.code == .timedOut {
            throw AppError(message: "KI-Server hat nicht innerhalb von \(Int(timeout)) s geantwortet.")
        } catch let error as URLError {
            throw AppError(message: "KI-Server nicht erreichbar (\(error.localizedDescription)). Läuft LM Studio mit „Im lokalen Netzwerk bereitstellen“?")
        }
    }
}

/// Einstellungen für das Werkzeug „KI-Sprachmodell“.
struct LLMSettingsSection: View {
    @AppStorage(AppSettings.Key.llmServer) private var server = ""
    @AppStorage(AppSettings.Key.llmModel) private var model = "qwen2.5-vl-7b-instruct"
    @AppStorage(AppSettings.Key.llmSystem) private var system = LLMClient.defaultSystem
    @AppStorage(AppSettings.Key.llmPrompt) private var prompt = LLMClient.defaultPrompt
    @AppStorage(AppSettings.Key.llmExamples) private var useExamples = false
    @AppStorage(AppSettings.Key.llmExampleCount) private var exampleCount = 1
    @AppStorage(AppSettings.Key.llmImageSize) private var imageSize = 768
    @AppStorage(AppSettings.Key.llmTimeout) private var timeout = 15.0

    @State private var status: String?
    @State private var models: [String] = []
    @State private var testing = false

    var body: some View {
        Group {
            Section {
                TextField("Server, z. B. http://192.168.178.20:1234", text: $server)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if models.isEmpty {
                    TextField("Modell", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    Picker("Modell", selection: $model) {
                        ForEach(models.contains(model) ? models : [model] + models, id: \.self) { Text($0).tag($0) }
                    }
                }
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Verbindung testen und Modelle laden")
                        if testing { Spacer(); ProgressView() }
                    }
                }
                .disabled(testing)
                if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("KI-Sprachmodell: Verbindung")
            } footer: {
                Text("Adresse des PCs mit LM Studio im selben Netz, Port 1234. In LM Studio unter „Developer“ den Server starten und „Im lokalen Netzwerk bereitstellen“ einschalten; in der Windows-Firewall Port 1234 freigeben. Die IP-Adresse des PCs zeigt LM Studio dort an.")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("Anwendung beschreiben").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $system).frame(minHeight: 90)
                }
                VStack(alignment: .leading) {
                    Text("Prüfanweisung").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $prompt).frame(minHeight: 70)
                }
                Toggle("Beispielbilder mitschicken", isOn: $useExamples)
                if useExamples {
                    Stepper("Je \(exampleCount) iO- und niO-Bild", value: $exampleCount, in: 1...3)
                }
                Picker("Bildgröße", selection: $imageSize) {
                    Text("512 px (schnell)").tag(512)
                    Text("768 px").tag(768)
                    Text("1024 px (genauer)").tag(1024)
                }
                VStack(alignment: .leading) {
                    Text("Zeitlimit \(Int(timeout)) s")
                    Slider(value: $timeout, in: 3...60, step: 1)
                }
                Button("Texte auf Vorschlag zurücksetzen") {
                    system = LLMClient.defaultSystem
                    prompt = LLMClient.defaultPrompt
                }
            } header: {
                Text("KI-Sprachmodell: Prüfung")
            } footer: {
                Text("Das Modell merkt sich zwischen zwei Prüfungen nichts: Beschreibung, Anweisung und, falls eingeschaltet, die Beispielbilder werden bei jeder Prüfung mitgeschickt. Beispielbilder sind die zuletzt angelernten iO- und niO-Teile. Jedes Bild verlängert die Antwortzeit. Antwortet der Server nicht, ist das Ergebnis niO mit Hinweis.")
            }
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let start = Date()
        do {
            let list = try await LLMClient.models(server: server)
            models = list
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if list.isEmpty {
                status = "Server erreichbar (\(ms) ms), aber kein Modell geladen."
            } else {
                if !list.contains(model) { model = list.first { $0.lowercased().contains("vl") } ?? list[0] }
                status = "Verbunden (\(ms) ms). Modelle: \(list.joined(separator: ", "))"
            }
        } catch {
            status = error.localizedDescription
        }
    }
}
