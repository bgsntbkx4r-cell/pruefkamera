import SwiftUI

/// Lässt das KI-Sprachmodell aus einem iO-Bild die Prüftexte vorschlagen. Der Vorschlag ist editierbar
/// und wird erst mit „Übernehmen“ in die Einstellungen geschrieben.
struct LLMDraftSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var classifier: Classifier
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppSettings.Key.llmSystem) private var system = LLMClient.defaultSystem
    @AppStorage(AppSettings.Key.llmPart) private var part = ""
    @AppStorage(AppSettings.Key.llmQuestion) private var question = LLMClient.defaultQuestion
    @AppStorage(AppSettings.Key.llmMode) private var modeRaw = LLMClient.Mode.question.rawValue
    @AppStorage(AppSettings.Key.llmYesMeans) private var yesMeansRaw = Verdict.nio.rawValue

    @State private var focus = ""
    @State private var scope = LLMClient.Scope.generic
    @State private var withNIO = true
    @State private var draft: LLMClient.Draft?
    @State private var busy = false
    @State private var message: String?
    @State private var seconds: Double?

    private var hasNIO: Bool { classifier.samples.contains { $0.label == .nio } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Erkennen", selection: $scope) {
                        ForEach(LLMClient.Scope.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Worauf kommt es an? (optional), z. B. „Mine muss sichtbar sein“", text: $focus, axis: .vertical)
                    if hasNIO {
                        Toggle("Zuletzt angelerntes niO-Teil als Gegenbeispiel", isOn: $withNIO)
                    }
                    Button {
                        Task { await run() }
                    } label: {
                        HStack {
                            Label(draft == nil ? "Aktuelles Bild beschreiben lassen" : "Neu erstellen", systemImage: "camera.viewfinder")
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy)
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("1. iO-Teil unter die Kamera legen")
                } footer: {
                    Text("„Teileart allgemein“: Das Bild ist nur ein Beispiel, erkannt werden beliebige Ausführungen (ohne Farbe, Aufdruck, Lage). „Genau dieses Teil“: Die Beschreibung enthält Farbe, Form und Aufdruck, andere Ausführungen gelten als falsches Teil. Das aktuelle Kamerabild (bei aktiver ROI nur der Ausschnitt) geht an das Modell. Es schlägt eine Beschreibung, das erwartete Teil und eine Ja/Nein-Prüffrage vor. Mit einem niO-Gegenbeispiel kann es die Frage auf den Unterschied zuschneiden. Das dauert einige Sekunden.")
                }

                if draft != nil {
                    Section {
                        VStack(alignment: .leading) {
                            Text("Anwendung beschreiben").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: binding(\.application)).frame(minHeight: 120)
                        }
                        VStack(alignment: .leading) {
                            Text("Erwartetes Teil").font(.caption).foregroundStyle(.secondary)
                            TextField("", text: binding(\.part))
                        }
                        VStack(alignment: .leading) {
                            Text("Ja/Nein-Frage (Ja = iO)").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: binding(\.question)).frame(minHeight: 50)
                        }
                    } header: {
                        Text("2. Vorschlag prüfen und anpassen")
                    } footer: {
                        Text((seconds.map { String(format: "Erstellt in %.1f s. ", $0) } ?? "")
                             + "Mit „Übernehmen“ werden die Texte in die Einstellungen geschrieben. Mit einer Frage wird die Prüfart „Ja/Nein-Frage“ und „Bei „Ja“ ist das Teil“ auf iO gestellt; ist das Frage-Feld leer, bleiben Frage und Prüfart unverändert.")
                    }
                }
            }
            .navigationTitle("Prüftexte erstellen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Übernehmen") { apply() }
                        .disabled(draft == nil || busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func binding(_ key: WritableKeyPath<LLMClient.Draft, String>) -> Binding<String> {
        Binding(
            get: { draft?[keyPath: key] ?? "" },
            set: { draft?[keyPath: key] = $0 }
        )
    }

    private func run() async {
        busy = true
        defer { busy = false }
        message = nil
        let start = Date()
        do {
            draft = try await model.draftLLMTexts(focus: focus, scope: scope, withNIO: hasNIO && withNIO)
            seconds = Date().timeIntervalSince(start)
        } catch {
            message = error.localizedDescription
        }
    }

    private func apply() {
        guard let draft else { return }
        if !draft.application.isEmpty { system = draft.application }
        part = draft.part
        // Nur mit einer neuen Frage auf „Ja/Nein-Frage, Ja = iO“ umstellen; sonst bleibt die bisherige Einstellung.
        if !draft.question.isEmpty {
            question = draft.question
            modeRaw = LLMClient.Mode.question.rawValue
            yesMeansRaw = Verdict.io.rawValue
        }
        dismiss()
    }
}
