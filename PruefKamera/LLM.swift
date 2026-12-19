import Foundation
import SwiftUI
import UIKit

// Werkzeug „KI-Sprachmodell“: Das ROI-Bild geht mit einer Prüfanweisung an ein Bild-Sprachmodell
// auf dem PC (LM Studio, OpenAI-kompatible Schnittstelle). Die Antwort kommt in festem JSON-Format.

/// Antwort des Sprachmodells.
struct LLMVerdict {
    let verdict: Verdict
    /// Wahrscheinlichkeit der Entscheidung laut Modell (aus den Token-Wahrscheinlichkeiten); nil, wenn der Server sie nicht liefert.
    let confidence: Double?
    let reason: String
    /// Rohtext der Antwort (für Historie und Fehlersuche).
    let raw: String
    /// Bildzustand aus der festen Liste (z. B. „normal“, „mehrere_teile“); nil bei alten Servern ohne Schema.
    var state: ImageState? = nil
    /// Kurzer Hinweis für den Bediener (reine Information, ändert die Entscheidung nicht).
    var hint: String? = nil
}

/// Fester Bildzustand, den das Modell vor der Entscheidung angibt. Alles außer „normal“ ergibt immer niO.
enum ImageState: String, CaseIterable {
    case normal
    case keinTeil = "kein_teil"
    case falschesTeil = "falsches_teil"
    case mehrereTeile = "mehrere_teile"
    case zuDunkel = "zu_dunkel"
    case zuHell = "zu_hell"
    case unscharfVerdeckt = "unscharf_verdeckt"
    case sonstiges

    var title: String {
        switch self {
        case .normal: return "Normal"
        case .keinTeil: return "Kein Teil"
        case .falschesTeil: return "Falsches Teil"
        case .mehrereTeile: return "Mehrere Teile"
        case .zuDunkel: return "Bild zu dunkel"
        case .zuHell: return "Bild zu hell"
        case .unscharfVerdeckt: return "Unscharf / verdeckt"
        case .sonstiges: return "Auffälligkeit"
        }
    }

    /// Erklärung für das Modell.
    var meaning: String {
        switch self {
        case .normal: return "genau ein erwartetes Teil, gut zu erkennen"
        case .keinTeil: return "kein Prüfteil im Bild (leere Unterlage)"
        case .falschesTeil: return "ein anderes Objekt als das erwartete Teil"
        case .mehrereTeile: return "mehr als ein Prüfteil im Bild"
        case .zuDunkel: return "Bild fast schwarz oder zu dunkel zum Beurteilen"
        case .zuHell: return "Bild fast weiß oder überbelichtet"
        case .unscharfVerdeckt: return "unscharf, verwackelt oder durch Hand oder Gegenstand verdeckt"
        case .sonstiges: return "eine andere Auffälligkeit, die eine Bewertung verhindert"
        }
    }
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

    /// Prüfart: freie Anweisung (Modell entscheidet iO/niO) oder Ja/Nein-Frage (App ordnet zu).
    enum Mode: String, CaseIterable, Identifiable {
        case instruction = "anweisung"
        case question = "frage"
        var id: String { rawValue }
        var title: String { self == .instruction ? "Freie Anweisung" : "Ja/Nein-Frage" }
    }

    static let defaultQuestion = "Ist das Merkmal sichtbar?"

    /// Die Schlüssel sind so benannt, dass sie alphabetisch in der gewünschten Reihenfolge stehen:
    /// Das Modell schreibt zuerst, was es sieht („beobachtung“), und entscheidet erst danach.
    /// (Der Body wird mit sortierten Schlüsseln erzeugt; LM Studio erzeugt die Felder in Schema-Reihenfolge.)
    /// Feldnamen alphabetisch in Arbeitsreihenfolge: erst „bauteil_vorhanden“, dann „beobachtung“,
    /// zuletzt die Entscheidung. Eine selbst geschätzte Sicherheit fragen wir nicht ab (das Modell rät sie);
    /// die Sicherheit kommt aus den Token-Wahrscheinlichkeiten.
    private static func decisionKey(_ mode: Mode) -> String { mode == .instruction ? "ergebnis" : "ja_nein" }

    /// Reihenfolge (alphabetisch = Erzeugungsreihenfolge): beobachtung → bildzustand → ergebnis/ja_nein → meldung.
    /// Die Meldung für den Bediener kommt zuletzt und kann die Entscheidung daher nicht beeinflussen.
    private static func schema(_ mode: Mode) -> [String: Any] {
        let decision = decisionKey(mode)
        let properties: [String: Any] = [
            "beobachtung": ["type": "string"],
            "bildzustand": ["type": "string", "enum": ImageState.allCases.map(\.rawValue)],
            decision: mode == .instruction
                ? ["type": "string", "enum": ["iO", "niO"]]
                : ["type": "string", "enum": ["ja", "nein"]],
            "meldung": ["type": "string"],
        ]
        let required = ["beobachtung", "bildzustand", decision, "meldung"]
        return [
            "type": "json_schema",
            "json_schema": [
                "name": "pruefergebnis",
                "strict": true,
                "schema": [
                    "type": "object",
                    "properties": properties,
                    "required": required,
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ]
    }

    private static func formatHint(_ mode: Mode, part: String) -> String {
        let expected = part.isEmpty ? "das in der Anwendung beschriebene Prüfteil" : part
        let states = ImageState.allCases.map { "\"\($0.rawValue)\" = \($0.meaning)" }.joined(separator: "; ")
        let decision = mode == .instruction ? "\"ergebnis\": \"iO\" oder \"niO\"" : "\"ja_nein\": \"ja\" oder \"nein\""
        let decide = mode == .instruction
            ? "3. ergebnis: Entscheide streng nach der Prüfanweisung. Das Ergebnis muss zur Beobachtung passen."
            : "3. ja_nein: Beantworte die Frage. Die Antwort muss zur Beobachtung passen."
        return """
        Erwartet wird genau ein Teil: \(expected).
        Antworte ausschließlich mit JSON in dieser Reihenfolge: {"beobachtung": "...", "bildzustand": "...", \(decision), "meldung": "..."}.
        1. beobachtung: Beschreibe sachlich in ein bis zwei Sätzen, was im Bild zu sehen ist, auch Unerwartetes (andere Gegenstände, Anzahl der Teile, Helligkeit, Schärfe).
        2. bildzustand: Wähle genau einen Wert: \(states). Wähle "normal", wenn das Bild bewertbar ist.
        \(decide)
        4. meldung: Ein kurzer, konkreter Satz für den Maschinenbediener, was los ist und was er tun kann. Ist alles normal, fasse das Ergebnis kurz zusammen.
        """
    }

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
    /// Bei `mode == .question` ist `prompt` die Ja/Nein-Frage und `yesMeans` das Ergebnis bei „ja“.
    static func inspect(image: Data, server: String, model: String, system: String, prompt: String,
                        mode: Mode = .instruction, yesMeans: Verdict = .nio, part: String = "",
                        examples: [LLMExample], timeout: Double) async throws -> LLMVerdict {
        let part = part.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = baseURL(server) else { throw AppError(message: "Serveradresse ungültig.") }

        func label(_ v: Verdict) -> String {
            guard mode == .question else { return v.rawValue }
            return (v == yesMeans) ? "Antwort ja" : "Antwort nein"
        }
        let task = mode == .question ? "Frage: \(prompt)" : "Prüfanweisung: \(prompt)"

        var content: [[String: Any]] = [["type": "text", "text": task]]
        if !examples.isEmpty {
            content.append(["type": "text", "text": "Beispiele mit richtiger Bewertung:"])
            for (i, example) in examples.enumerated() {
                content.append(["type": "text", "text": "Beispiel \(i + 1): \(label(example.label))"])
                content.append(imagePart(example.jpeg))
            }
            content.append(["type": "text", "text": "Bewerte jetzt dieses Bild:"])
        } else {
            content.append(["type": "text", "text": "Bewerte dieses Bild:"])
        }
        content.append(imagePart(image))

        var body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": 500,
            "stream": false,
            "messages": [
                ["role": "system", "content": system + "\n\n" + formatHint(mode, part: part)],
                ["role": "user", "content": content],
            ],
            "response_format": schema(mode),
            // Token-Wahrscheinlichkeiten, um die Sicherheit der Entscheidung zu berechnen (falls der Server sie liefert).
            "logprobs": true,
            "top_logprobs": 3,
        ]

        let url = base.appendingPathComponent("v1/chat/completions")
        var (status, data) = try await post(url, body: body, timeout: timeout)
        if status >= 400 && status < 500 {
            // Ältere Server kennen kein JSON-Schema: ohne erneut versuchen, das Format steht auch im Text.
            body["response_format"] = nil
            body["logprobs"] = nil
            body["top_logprobs"] = nil
            (status, data) = try await post(url, body: body, timeout: timeout)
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
        var result = try parse(text, mode: mode, yesMeans: yesMeans)
        // Sicherheit: bei normalem Bild die der Entscheidung, sonst die des gemeldeten Bildzustands.
        let key = (result.state == nil || result.state == .normal) ? decisionKey(mode) : "bildzustand"
        if let p = decisionProbability(choices.first?["logprobs"], key: key) {
            result = LLMVerdict(verdict: result.verdict, confidence: p, reason: result.reason, raw: result.raw,
                                state: result.state, hint: result.hint)
        }
        return result
    }

    /// Wahrscheinlichkeit des Tokens direkt nach `"<key>": "` aus den Logprobs (OpenAI-Format).
    static func decisionProbability(_ logprobs: Any?, key: String) -> Double? {
        guard let lp = logprobs as? [String: Any], let content = lp["content"] as? [[String: Any]] else { return nil }
        var text = ""
        var armed = false
        for entry in content {
            guard let token = entry["token"] as? String else { continue }
            if armed {
                let t = token.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                if !t.isEmpty, let logprob = (entry["logprob"] as? NSNumber)?.doubleValue {
                    return exp(logprob)
                }
                continue
            }
            text += token
            let compact = text.replacingOccurrences(of: " ", with: "")
            if compact.hasSuffix("\"\(key)\":\"") || compact.hasSuffix("\"\(key)\":") { armed = true }
        }
        return nil
    }

    /// Liest das JSON aus der Antwort, auch wenn das Modell Text darum herum schreibt.
    static func parse(_ text: String, mode: Mode = .instruction, yesMeans: Verdict = .nio) throws -> LLMVerdict {
        var candidate = text
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            candidate = String(text[start...end])
        }
        if let data = candidate.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let observation = (obj["beobachtung"] as? String) ?? (obj["begruendung"] as? String) ?? ""
            let hint = (obj["meldung"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let state = (obj["bildzustand"] as? String).flatMap { raw in
                ImageState(rawValue: raw.lowercased().trimmingCharacters(in: .whitespaces)) ?? .sonstiges
            }
            // Nicht bewertbares Bild: immer niO, unabhängig von der Antwort auf die Frage.
            if let state, state != .normal {
                return LLMVerdict(verdict: .nio, confidence: nil, reason: "\(state.title): \(observation)", raw: text,
                                  state: state, hint: hint)
            }
            let verdict: Verdict
            var reason = observation
            if mode == .question, let answer = obj["ja_nein"] as? String {
                let yes = answer.lowercased().hasPrefix("j")
                verdict = yes ? yesMeans : (yesMeans == .io ? .nio : .io)
                reason = "\(yes ? "Ja" : "Nein"): \(observation)"
            } else {
                let e = (obj["ergebnis"] as? String ?? "").lowercased().replacingOccurrences(of: " ", with: "")
                verdict = e.hasPrefix("io") ? .io : .nio
            }
            return LLMVerdict(verdict: verdict, confidence: nil, reason: reason, raw: text, state: state, hint: hint)
        }
        throw AppError(message: "KI-Antwort enthält kein lesbares Ergebnis: \(text.prefix(120))")
    }

    /// Vorschlag für die Prüftexte, vom Modell aus einem iO-Bild erstellt.
    struct Draft {
        var application: String
        var part: String
        var question: String
    }

    /// Lässt das Modell aus einem iO-Bild (und optional einem niO-Bild) Anwendungsbeschreibung,
    /// erwartetes Teil und eine Ja/Nein-Prüffrage vorschlagen. Die Frage ist so gestellt, dass „ja“ = iO.
    /// Wie eng das Teil beschrieben wird: jede Ausführung der Teileart oder genau dieses Teil.
    enum Scope: String, CaseIterable, Identifiable {
        case generic, specific
        var id: String { rawValue }
        var title: String { self == .generic ? "Teileart allgemein" : "Genau dieses Teil" }
    }

    static func describe(io: Data, nio: Data?, focus: String, scope: Scope = .generic,
                         server: String, model: String, timeout: Double) async throws -> Draft {
        guard let base = baseURL(server) else { throw AppError(message: "Serveradresse ungültig.") }
        let focus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        var task = """
        Du richtest eine automatische Prüfkamera in einer Fertigungs- oder Montagelinie ein. Das erste Bild zeigt ein Teil im Gutzustand (iO). Erstelle daraus die Texte für die spätere Prüfung, sachlich und auf Deutsch:
        - anwendung: 2 bis 4 Sätze. Beginne mit „Du bist die Prüfkamera einer Fertigungslinie.“ \(scope == .generic ? scopeGeneric : scopeSpecific) Nenne dann, worauf bei der Prüfung zu achten ist. Erwähne nie Lage, Neigung, Untergrund oder Hintergrund, denn diese ändern sich von Teil zu Teil.
        - erwartetes_teil: kurze Bezeichnung des Teils mit Artikel, \(scope == .generic ? "allgemein, ohne Farbe, z. B. „ein Kugelschreiber“" : "mit den Merkmalen, die es eindeutig machen, z. B. „ein weißer Kugelschreiber mit blauem Logo“").
        - frage: eine einzige Ja/Nein-Frage zu einem sichtbaren Prüfmerkmal. Sie muss für das iO-Bild mit „ja“ beantwortet werden, z. B. „Ist die Schraube vollständig eingedreht?“.
        """
        if nio != nil {
            task += "\nDas zweite Bild zeigt ein fehlerhaftes Teil (niO). Wähle die Frage so, dass sie genau den Unterschied zwischen iO und niO prüft: iO-Bild = ja, niO-Bild = nein."
        }
        if !focus.isEmpty {
            task += "\nDer Anwender sagt, worauf es ankommt: „\(focus)“. Diese Vorgabe hat Vorrang vor allem anderen: Übernimm sie sinngemäß in die Anwendungsbeschreibung, und die Frage soll genau das prüfen. Steht dort, dass beliebige oder alle Ausführungen erkannt werden sollen, beschreibe keine Farbe, keinen Aufdruck und keine Form dieses einen Exemplars."
        }
        var content: [[String: Any]] = [["type": "text", "text": task], ["type": "text", "text": "Bild 1 (iO):"], imagePart(io)]
        if let nio {
            content.append(["type": "text", "text": "Bild 2 (niO):"])
            content.append(imagePart(nio))
        }
        let schema: [String: Any] = [
            "type": "json_schema",
            "json_schema": [
                "name": "pruefvorschlag",
                "strict": true,
                "schema": [
                    "type": "object",
                    "properties": [
                        "anwendung": ["type": "string"],
                        "erwartetes_teil": ["type": "string"],
                        "frage": ["type": "string"],
                    ] as [String: Any],
                    "required": ["anwendung", "erwartetes_teil", "frage"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ]
        var body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": 600,
            "stream": false,
            "messages": [
                ["role": "system", "content": "Antworte ausschließlich mit JSON: {\"anwendung\": \"...\", \"erwartetes_teil\": \"...\", \"frage\": \"...\"}."],
                ["role": "user", "content": content],
            ],
            "response_format": schema,
        ]
        let url = base.appendingPathComponent("v1/chat/completions")
        var (status, data) = try await post(url, body: body, timeout: max(timeout, 30))
        if status >= 400 && status < 500 {
            body["response_format"] = nil
            (status, data) = try await post(url, body: body, timeout: max(timeout, 30))
        }
        guard status < 300 else {
            throw AppError(message: "KI-Server antwortet mit Fehler \(status): \((String(data: data, encoding: .utf8) ?? "").prefix(200))")
        }
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            var text = message["content"] as? String
        else { throw AppError(message: "Antwort des KI-Servers nicht lesbar.") }
        if let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b { text = String(text[a...b]) }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw AppError(message: "KI-Antwort enthält keinen lesbaren Vorschlag: \(text.prefix(120))")
        }
        func field(_ k: String) -> String { ((obj[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return Draft(application: field("anwendung"), part: field("erwartetes_teil"), question: field("frage"))
    }

    private static let scopeGeneric = "Das Bild ist nur ein Beispiel: Geprüft werden sollen alle Ausführungen dieser Teileart. Beschreibe deshalb nur, was jedes solche Teil hat (Teileart, typische Bestandteile), und nenne keine Farbe, keinen Aufdruck und keine Besonderheit dieses einen Exemplars. Schreibe ausdrücklich, dass beliebige Ausführungen erlaubt sind."
    private static let scopeSpecific = "Geprüft werden soll genau dieses Teil. Beschreibe es so, dass man es von ähnlichen Teilen unterscheiden kann: Form, Farbe, Aufdruck oder Beschriftung und weitere auffällige Merkmale."

    /// Ein Modell auf dem Server. `vision`/`loaded` sind nil, wenn der Server das nicht verrät.
    struct ModelInfo: Hashable {
        let id: String
        let vision: Bool?
        let loaded: Bool?

        var label: String {
            var tags: [String] = []
            if vision == true { tags.append("Bild") }
            if vision == false { tags.append("nur Text") }
            if loaded == true { tags.append("geladen") }
            return tags.isEmpty ? id : "\(id) (\(tags.joined(separator: ", ")))"
        }
    }

    /// Verfügbare Modelle. Zuerst LM Studios eigene Liste (zeigt alle heruntergeladenen Modelle mit Typ),
    /// sonst die OpenAI-kompatible Liste GET /v1/models. Text-Einbettungsmodelle werden ausgeblendet.
    static func models(server: String, timeout: Double = 5) async throws -> [ModelInfo] {
        guard let base = baseURL(server) else { throw AppError(message: "Serveradresse ungültig.") }
        func get(_ path: String) async throws -> (Int, [[String: Any]]?) {
            var request = URLRequest(url: base.appendingPathComponent(path))
            request.timeoutInterval = timeout
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (status, (json?["data"] as? [[String: Any]]) ?? (json?["models"] as? [[String: Any]]))
        }
        if let (status, list) = try? await get("api/v0/models"), status < 300, let list, !list.isEmpty {
            let models = list.compactMap { entry -> ModelInfo? in
                guard let id = (entry["id"] as? String) ?? (entry["key"] as? String) else { return nil }
                let type = (entry["type"] as? String)?.lowercased()
                if type == "embeddings" || type == "embedding" { return nil }
                let vision: Bool? = type.map { $0 == "vlm" } ?? (entry["vision"] as? Bool)
                let loaded: Bool? = (entry["state"] as? String).map { $0 == "loaded" }
                return ModelInfo(id: id, vision: vision, loaded: loaded)
            }
            if !models.isEmpty { return models }
        }
        let (status, list) = try await get("v1/models")
        guard status < 300, let list else {
            throw AppError(message: "Server erreichbar, aber keine Modellliste (Status \(status)).")
        }
        return list.compactMap { $0["id"] as? String }
            .filter { !$0.lowercased().contains("embed") }
            .map { ModelInfo(id: $0, vision: nil, loaded: nil) }
    }

    /// Gespeicherte Modellliste (damit die Auswahl auch nach einem Neustart der App da ist).
    static var savedModels: [ModelInfo] {
        get {
            (UserDefaults.standard.array(forKey: "llmModelList") as? [[String: Any]] ?? []).compactMap { d in
                guard let id = d["id"] as? String else { return nil }
                return ModelInfo(id: id, vision: d["vision"] as? Bool, loaded: d["loaded"] as? Bool)
            }
        }
        set {
            UserDefaults.standard.set(newValue.map { m -> [String: Any] in
                var d: [String: Any] = ["id": m.id]
                if let v = m.vision { d["vision"] = v }
                if let l = m.loaded { d["loaded"] = l }
                return d
            }, forKey: "llmModelList")
        }
    }

    private static func post(_ url: URL, body: [String: Any], timeout: Double) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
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
    @AppStorage(AppSettings.Key.llmMode) private var modeRaw = LLMClient.Mode.question.rawValue
    @AppStorage(AppSettings.Key.llmQuestion) private var question = LLMClient.defaultQuestion
    @AppStorage(AppSettings.Key.llmYesMeans) private var yesMeansRaw = Verdict.nio.rawValue
    @AppStorage(AppSettings.Key.llmPart) private var part = ""

    @State private var status: String?
    @State private var models: [LLMClient.ModelInfo] = LLMClient.savedModels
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
                        if !models.contains(where: { $0.id == model }) {
                            Text("\(model) (nicht auf dem Server)").tag(model)
                        }
                        ForEach(models, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .pickerStyle(.navigationLink)
                    if let selected = models.first(where: { $0.id == model }), selected.vision == false {
                        Text("Dieses Modell kann keine Bilder verarbeiten. Bitte ein Bild-Sprachmodell wählen (z. B. Qwen2.5-VL oder Gemma 3).")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                Button {
                    Task { await test(pickModel: true) }
                } label: {
                    HStack {
                        Text(models.isEmpty ? "Verbindung testen und Modelle laden" : "Modellliste aktualisieren")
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
                Text("Die Modellliste zeigt alle in LM Studio heruntergeladenen Modelle; „Bild“ = kann Bilder verarbeiten. Ein nicht geladenes Modell lädt LM Studio bei der ersten Prüfung selbst (das dauert einmalig etwas länger). Adresse des PCs mit LM Studio im selben Netz, Port 1234. In LM Studio unter „Developer“ den Server starten und „Im lokalen Netzwerk bereitstellen“ einschalten; in der Windows-Firewall Port 1234 freigeben. Die IP-Adresse des PCs zeigt LM Studio dort an.")
            }

            Section {
                VStack(alignment: .leading) {
                    Text("Anwendung beschreiben").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $system).frame(minHeight: 90)
                }
                VStack(alignment: .leading) {
                    Text("Erwartetes Teil, z. B. „ein Kugelschreiber“").font(.caption).foregroundStyle(.secondary)
                    TextField("leer = Teil aus der Anwendungsbeschreibung", text: $part)
                }
                Picker("Prüfart", selection: $modeRaw) {
                    ForEach(LLMClient.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if modeRaw == LLMClient.Mode.question.rawValue {
                    VStack(alignment: .leading) {
                        Text("Frage, die das Modell mit Ja oder Nein beantwortet").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $question).frame(minHeight: 50)
                    }
                    Picker("Bei „Ja“ ist das Teil", selection: $yesMeansRaw) {
                        Text("niO").tag(Verdict.nio.rawValue)
                        Text("iO").tag(Verdict.io.rawValue)
                    }
                } else {
                    VStack(alignment: .leading) {
                        Text("Prüfanweisung").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $prompt).frame(minHeight: 70)
                    }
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
                    question = LLMClient.defaultQuestion
                }
            } header: {
                Text("KI-Sprachmodell: Prüfung")
            } footer: {
                Text("Tipp: Im Modus „Anlernen“ kann das Modell mit „Prüftexte vom Modell erstellen lassen“ Beschreibung, erwartetes Teil und Frage aus einem iO-Bild vorschlagen. Bildzustand: Das Modell meldet vor der Entscheidung, ob das Bild bewertbar ist (normal, kein Teil, falsches Teil, mehrere Teile, zu dunkel, zu hell, unscharf/verdeckt, sonstiges). Alles außer „normal“ ergibt immer niO. Dazu schreibt es eine kurze Meldung für den Bediener, die die Entscheidung nicht verändert. Das erwartete Teil hilft ihm, falsche oder mehrere Teile zu erkennen. Ja/Nein-Frage (empfohlen): Das Modell beschreibt, was es sieht, und beantwortet nur eine beobachtbare Frage, z. B. „Ist die Kugelschreibermine sichtbar?“. Ob „Ja“ iO oder niO bedeutet, legt die App fest. Freie Anweisung: Das Modell entscheidet iO/niO selbst. In beiden Fällen schreibt es zuerst die Beobachtung und entscheidet danach. Das Modell merkt sich zwischen zwei Prüfungen nichts: Beschreibung, Anweisung und, falls eingeschaltet, die Beispielbilder werden bei jeder Prüfung mitgeschickt. Beispielbilder sind die zuletzt angelernten iO- und niO-Teile. Jedes Bild verlängert die Antwortzeit. Antwortet der Server nicht, ist das Ergebnis niO mit Hinweis.")
            }
        }
        .task { if !server.isEmpty { await test(pickModel: false) } }
    }

    /// pickModel: Nur wenn der Bediener selbst auf den Knopf drückt (oder noch kein Modell gewählt ist),
    /// wird ein fehlendes Modell durch ein vorhandenes ersetzt. Das automatische Aktualisieren beim Öffnen
    /// der Einstellungen ändert das Prüfmodell nie ohne Zutun.
    private func test(pickModel: Bool) async {
        testing = true
        defer { testing = false }
        let start = Date()
        do {
            let list = try await LLMClient.models(server: server)
            models = list
            LLMClient.savedModels = list
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if list.isEmpty {
                status = "Server erreichbar (\(ms) ms), aber kein Modell vorhanden."
            } else {
                let missing = !list.contains(where: { $0.id == model })
                if missing && (pickModel || model.isEmpty) {
                    model = (list.first { $0.vision == true } ?? list.first { $0.id.lowercased().contains("vl") } ?? list[0]).id
                }
                var text = "Verbunden (\(ms) ms), \(list.count) Modelle gefunden."
                if missing && !pickModel && !model.isEmpty {
                    text += " Das eingestellte Modell „\(model)“ ist nicht auf dem Server."
                }
                status = text
            }
        } catch {
            status = error.localizedDescription
        }
    }
}
