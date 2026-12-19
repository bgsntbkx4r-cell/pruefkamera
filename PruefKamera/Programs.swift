import SwiftUI

/// Ein Prüfprogramm: eigener Speicherplatz für alle Einstellungen, angelernte Bilder, ROI, Modell,
/// Historie und Statistik einer Prüfanwendung.
struct Program: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    let created: Date
}

/// Verwaltet die Programme. Das aktive Programm liegt „live“ in den normalen Ordnern und UserDefaults,
/// damit der restliche Code unverändert bleibt. Beim Wechsel wird es in seinen Programmordner geräumt
/// und das neue Programm an seine Stelle gelegt (Verschieben, nicht Kopieren, daher auch bei großer Historie schnell).
@MainActor
final class ProgramStore: ObservableObject {
    @Published private(set) var programs: [Program] = []
    @Published private(set) var activeID: UUID
    @Published var message: String?

    private let model: AppModel
    /// Ordner, die zu einem Programm gehören (im App-Speicher).
    nonisolated static let folders = ["SamplesV2", "History", "ROI", "Model"]
    private static let activeKey = "activeProgram"
    private let root = Storage.directory("Programs")
    private var indexURL: URL { root.appendingPathComponent("index.json") }

    init(model: AppModel) {
        self.model = model
        let stored = (try? Data(contentsOf: Storage.directory("Programs").appendingPathComponent("index.json")))
            .flatMap { try? JSONDecoder().decode([Program].self, from: $0) } ?? []
        let active = UserDefaults.standard.string(forKey: Self.activeKey).flatMap(UUID.init(uuidString:))
        if let active, stored.contains(where: { $0.id == active }) {
            programs = stored
            activeID = active
        } else if let first = stored.first {
            programs = stored
            activeID = first.id
        } else {
            // Erster Start mit Programmen: der bisherige Stand wird „Programm 1“.
            let first = Program(id: UUID(), name: "Programm 1", created: Date())
            programs = [first]
            activeID = first.id
        }
        UserDefaults.standard.set(activeID.uuidString, forKey: Self.activeKey)
        saveIndex()
        recoverLiveFolders()
    }

    var active: Program? { programs.first { $0.id == activeID } }

    // MARK: Aktionen

    /// Ein neues Programm anlegen und aktivieren: leer (Standardeinstellungen) oder als Kopie des aktiven.
    func create(name: String, copyCurrent: Bool) {
        guard canSwitch() else { return }
        let program = Program(id: UUID(), name: uniqueName(name), created: Date())
        do {
            try saveActive()
            let target = folder(program.id)
            Storage.ensure(target)
            if copyCurrent {
                let source = folder(activeID)
                for name in Self.folders {
                    let from = source.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: from.path) {
                        try FileManager.default.copyItem(at: from, to: target.appendingPathComponent(name))
                    }
                }
                try? FileManager.default.copyItem(at: settingsURL(activeID), to: settingsURL(program.id))
                // Die Kopie beginnt mit leerer Historie und Statistik.
                try? FileManager.default.removeItem(at: target.appendingPathComponent("History"))
                if var settings = readSettings(program.id) {
                    settings["stats"] = nil
                    writeSettings(settings, for: program.id)
                }
            }
            programs.append(program)
            saveIndex()
            try activate(program.id)
            message = copyCurrent ? "Kopie „\(program.name)“ angelegt und aktiviert." : "Programm „\(program.name)“ angelegt und aktiviert."
        } catch {
            message = "Anlegen fehlgeschlagen: \(error.localizedDescription)"
            try? activate(activeID)
        }
    }

    func switchTo(_ id: UUID) {
        guard id != activeID, programs.contains(where: { $0.id == id }), canSwitch() else { return }
        do {
            try saveActive()
            try activate(id)
            message = "Programm „\(active?.name ?? "")“ aktiv."
        } catch {
            message = "Wechsel fehlgeschlagen: \(error.localizedDescription)"
            try? activate(activeID)
        }
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = programs.firstIndex(where: { $0.id == id }) else { return }
        programs[i].name = name
        saveIndex()
    }

    /// Löscht ein nicht aktives Programm mit allen Bildern.
    func delete(_ id: UUID) {
        guard id != activeID else { return }
        try? FileManager.default.removeItem(at: folder(id))
        programs.removeAll { $0.id == id }
        saveIndex()
    }

    /// Kurzinfo für die Liste (angelernte Teile und Prüfungen).
    func summary(_ id: UUID) -> String {
        let samplesIndex: URL
        let stats: Stats?
        if id == activeID {
            samplesIndex = Storage.base.appendingPathComponent("SamplesV2/index.json")
            stats = model.stats
        } else {
            samplesIndex = folder(id).appendingPathComponent("SamplesV2/index.json")
            stats = (readSettings(id)?["stats"] as? Data).flatMap { try? JSONDecoder().decode(Stats.self, from: $0) }
        }
        let samples = (try? Data(contentsOf: samplesIndex)).flatMap { try? JSONDecoder().decode([SampleInfo].self, from: $0) } ?? []
        let io = samples.filter { $0.label == .io }.count
        let tool = id == activeID
            ? AppSettings.tool
            : InspectionTool(rawValue: readSettings(id)?[AppSettings.Key.tool] as? String ?? "") ?? .anomaly
        return "\(tool.title) · \(io) iO / \(samples.count - io) niO angelernt · \(stats?.total ?? 0) Prüfungen"
    }

    // MARK: Intern

    private func canSwitch() -> Bool {
        if model.trainer.isTraining {
            message = "Bitte warten, bis das Training fertig ist."
            return false
        }
        if model.isBusy {
            message = "Bitte warten, bis die laufende Prüfung fertig ist."
            return false
        }
        return true
    }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func settingsURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("settings.plist") }

    /// Räumt das aktive Programm aus den Live-Ordnern in seinen Programmordner.
    private func saveActive() throws {
        let fm = FileManager.default
        let target = folder(activeID)
        Storage.ensure(target)
        for name in Self.folders {
            let live = Storage.base.appendingPathComponent(name)
            let dest = target.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            if fm.fileExists(atPath: live.path) { try fm.moveItem(at: live, to: dest) }
        }
        let defaults = UserDefaults.standard
        let persistent = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        var settings: [String: Any] = [:]
        for key in AppSettings.programKeys {
            if let value = persistent[key] { settings[key] = value }
        }
        writeSettings(settings, for: activeID)
    }

    /// Legt ein Programm in die Live-Ordner und lädt alles neu.
    private func activate(_ id: UUID) throws {
        let fm = FileManager.default
        let source = folder(id)
        for name in Self.folders {
            let live = Storage.base.appendingPathComponent(name)
            let stored = source.appendingPathComponent(name)
            if fm.fileExists(atPath: live.path) {
                // Nur möglich, wenn das aktive Programm nicht weggeräumt wurde: nicht überschreiben.
                if id == activeID { continue }
                try fm.removeItem(at: live)
            }
            if fm.fileExists(atPath: stored.path) { try fm.moveItem(at: stored, to: live) }
        }
        let defaults = UserDefaults.standard
        for key in AppSettings.programKeys { defaults.removeObject(forKey: key) }
        for (key, value) in readSettings(id) ?? [:] where AppSettings.programKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
        activeID = id
        defaults.set(id.uuidString, forKey: Self.activeKey)

        model.classifier.reloadFromDisk()
        model.history.reloadFromDisk()
        model.roi.reloadFromDisk()
        model.trainer.reloadFromDisk()
        model.reloadForProgram()
        let camera = model.camera
        camera.setLocked(false, persist: false)
        camera.selectCamera(AppSettings.camera)   // stellt eine gespeicherte Fixierung wieder her
        camera.applyLens()
        camera.setTorch(on: AppSettings.torchOn, level: AppSettings.torchLevel)
    }

    /// Falls die App mitten in einem Wechsel beendet wurde: fehlende Live-Ordner zurückholen.
    private func recoverLiveFolders() {
        let fm = FileManager.default
        for name in Self.folders {
            let live = Storage.base.appendingPathComponent(name)
            let stored = folder(activeID).appendingPathComponent(name)
            if !fm.fileExists(atPath: live.path), fm.fileExists(atPath: stored.path) {
                try? fm.moveItem(at: stored, to: live)
            }
        }
    }

    private func readSettings(_ id: UUID) -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsURL(id)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private func writeSettings(_ settings: [String: Any], for id: UUID) {
        Storage.ensure(folder(id))
        if let data = try? PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0) {
            try? data.write(to: settingsURL(id), options: .atomic)
        }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(programs) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func uniqueName(_ name: String) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Programm" : name.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = base
        var n = 2
        while programs.contains(where: { $0.name == candidate }) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return candidate
    }
}

/// Liste der Programme: wechseln, anlegen, kopieren, umbenennen, löschen.
struct ProgramsView: View {
    @EnvironmentObject private var programs: ProgramStore
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var newCopies = false
    @State private var showNew = false
    @State private var renaming: Program?
    @State private var renameText = ""
    @State private var deleting: Program?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(programs.programs) { program in
                        Button {
                            programs.switchTo(program.id)
                            if programs.activeID == program.id { dismiss() }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(program.name).font(.headline).foregroundStyle(.primary)
                                    Text(programs.summary(program.id)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if program.id == programs.activeID {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if program.id != programs.activeID {
                                Button("Löschen", role: .destructive) { deleting = program }
                            }
                            Button("Umbenennen") {
                                renameText = program.name
                                renaming = program
                            }
                            .tint(.blue)
                        }
                    }
                } footer: {
                    Text("Jedes Programm speichert alles für eine Prüfanwendung: Werkzeug, Kamera, Licht, ROI, angelernte Bilder, trainiertes Modell, KI-Texte, Historie und Statistik. Antippen zum Wechseln, nach links wischen zum Umbenennen oder Löschen. Die Adresse des KI-Servers gilt für alle Programme.")
                }
                if let message = programs.message {
                    Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Programme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Leeres Programm") { newCopies = false; newName = ""; showNew = true }
                        Button("Kopie des aktiven Programms") {
                            newCopies = true
                            newName = (programs.active?.name ?? "Programm") + " Kopie"
                            showNew = true
                        }
                    } label: {
                        Label("Neu", systemImage: "plus")
                    }
                }
            }
            .alert(newCopies ? "Kopie anlegen" : "Neues Programm", isPresented: $showNew) {
                TextField("Name, z. B. Kugelschreiber Mine", text: $newName)
                Button("Anlegen") { programs.create(name: newName, copyCurrent: newCopies) }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text(newCopies
                     ? "Übernimmt Einstellungen, ROI, angelernte Bilder und Modell des aktiven Programms. Historie und Statistik beginnen leer."
                     : "Beginnt mit Standardeinstellungen und ohne angelernte Bilder.")
            }
            .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Speichern") { if let p = renaming { programs.rename(p.id, to: renameText) } }
                Button("Abbrechen", role: .cancel) {}
            }
            .confirmationDialog("„\(deleting?.name ?? "")“ mit allen Bildern löschen?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { if let p = deleting { programs.delete(p.id) } }
            }
        }
    }
}
