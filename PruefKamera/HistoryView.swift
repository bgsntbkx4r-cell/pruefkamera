import SwiftUI

/// Zeigt den Inhalt des FIFO-Speichers, neueste Prüfung zuerst.
struct HistoryView: View {
    @EnvironmentObject private var history: HistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Group {
                if history.records.isEmpty {
                    ContentUnavailableView("Noch keine Prüfungen", systemImage: "tray",
                                           description: Text("Löse im Prüfmodus einen Trigger aus."))
                } else {
                    List(Array(history.records.reversed())) { record in
                        NavigationLink(value: record) {
                            HistoryRow(record: record, thumbnailURL: history.thumbnailURL(record))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Historie (\(history.records.count))")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: InspectionRecord.self) { record in
                HistoryPager(start: record.id)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Leeren", role: .destructive) { confirmClear = true }
                        .disabled(history.records.isEmpty)
                }
            }
            .confirmationDialog("Historie mit allen Bildern löschen?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { history.clear() }
            }
        }
    }
}

struct HistoryRow: View {
    let record: InspectionRecord
    let thumbnailURL: URL

    var body: some View {
        HStack(spacing: 12) {
            if record.hasImage, let image = UIImage(contentsOfFile: thumbnailURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(.secondarySystemBackground))
                    .frame(width: 44, height: 60)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(record.verdict.rawValue)
                    .font(.headline)
                    .foregroundStyle(record.verdict.color)
                Text(record.date, format: .dateTime.day().month().hour().minute().second())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Int((record.confidence * 100).rounded())) %")
                    .font(.callout.monospacedDigit())
                Text("\(record.durationMs) ms · \(record.source)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Blättern durch die Historie: nach links wischen = ältere Prüfung, nach rechts = neuere.
struct HistoryPager: View {
    @EnvironmentObject private var history: HistoryStore
    @State private var selection: UUID

    init(start: UUID) {
        _selection = State(initialValue: start)
    }

    private var list: [InspectionRecord] { Array(history.records.reversed()) }

    var body: some View {
        let list = self.list
        let index = list.firstIndex { $0.id == selection } ?? 0
        TabView(selection: $selection) {
            ForEach(list) { record in
                ScrollView {
                    HistoryDetail(record: record, imageURL: history.imageURL(record))
                }
                .tag(record.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .navigationTitle(list.isEmpty ? "Historie" : "\(list[index].verdict.rawValue) · \(index + 1) / \(list.count)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HistoryDetail: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var model: AppModel
    @State private var taught: String?
    let record: InspectionRecord
    let imageURL: URL
    @AppStorage(AppSettings.Key.showHeatmap) private var showHeatmap = true

    var body: some View {
        VStack(spacing: 12) {
            if let image = UIImage(contentsOfFile: imageURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        if showHeatmap, let ratios = history.heatmap(record), image.size.height > 0 {
                            HeatmapOverlay(ratios: ratios,
                                           region: record.roiRect ?? CGRect(x: 0, y: 0, width: 1, height: 1),
                                           aspect: image.size.width / image.size.height, angle: record.roiAngle ?? 0)
                        }
                        if let feature = record.featureRect, image.size.height > 0 {
                            ROIOverlay(rect: .constant(feature), color: .cyan, editable: false,
                                       aspect: image.size.width / image.size.height, angle: record.roiAngle ?? 0)
                        }
                        if let rect = record.roiRect, image.size.height > 0 {
                            ROIOverlay(rect: .constant(rect), color: record.verdict.color, editable: false,
                                       aspect: image.size.width / image.size.height, angle: record.roiAngle ?? 0)
                        }
                        if let defect = record.defectRect, image.size.height > 0 {
                            ROIOverlay(rect: .constant(defect), color: .red, editable: false,
                                       aspect: image.size.width / image.size.height, angle: record.roiAngle ?? 0)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if record.heatmap != nil || record.heatmapGrid != nil {
                            HeatmapToggle(isOn: $showHeatmap)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        // Ergebnis auf einen Blick, wie bei den angelernten Bildern.
                        Text(record.verdict.rawValue)
                            .font(.title3.weight(.heavy))
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(record.verdict.color, in: Capsule())
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(8)
                    }
            } else {
                ContentUnavailableView("Kein Bild gespeichert", systemImage: "photo")
            }
            ResultBanner(record: record)
                .padding(.horizontal)
            Text(record.date, format: .dateTime.day().month().year().hour().minute().second())
                .foregroundStyle(.secondary)
            if let score = record.anomalyScore, let threshold = record.threshold {
                Text(String(format: "Abweichung %.2f · Schwelle %.2f", score, threshold))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let score = record.matchScore {
                Text("Positionssuche: Übereinstimmung \(AppModel.percent(score))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if record.hasImage, FileManager.default.fileExists(atPath: imageURL.path) {
                VStack(spacing: 6) {
                    Text("Falsch bewertet? Bild als Beispiel anlernen:")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ForEach([Verdict.io, Verdict.nio], id: \.self) { label in
                            Button {
                                Task {
                                    await model.teachFromHistory(record, as: label)
                                    taught = model.error ?? model.info
                                }
                            } label: {
                                Text("Als \(label.rawValue) anlernen").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(label.color)
                            .disabled(model.isBusy)
                        }
                    }
                    if let taught {
                        Text(taught).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
    }
}
