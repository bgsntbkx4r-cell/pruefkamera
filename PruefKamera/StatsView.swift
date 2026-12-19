import SwiftUI
import Charts

/// Statistik des aktiven Programms: Zähler seit dem letzten Zurücksetzen und Verlauf aus der Historie.
struct StatsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var programs: ProgramStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    private struct Bucket: Identifiable {
        let id: Date
        let total: Int
        let nio: Int
        var rate: Double { total > 0 ? Double(nio) / Double(total) * 100 : 0 }
    }

    /// niO-Quote je Stunde (bzw. je Tag, wenn die Historie länger als 3 Tage reicht).
    private var buckets: [Bucket] {
        let records = history.records
        guard let first = records.first?.date, let last = records.last?.date else { return [] }
        let byDay = last.timeIntervalSince(first) > 3 * 86400
        let calendar = Calendar.current
        let groups = Dictionary(grouping: records) { r in
            byDay ? calendar.startOfDay(for: r.date)
                  : calendar.dateInterval(of: .hour, for: r.date)?.start ?? r.date
        }
        return groups.map { Bucket(id: $0.key, total: $0.value.count, nio: $0.value.filter { $0.verdict == .nio }.count) }
            .sorted { $0.id < $1.id }
    }

    var body: some View {
        let stats = model.stats
        NavigationStack {
            List {
                Section {
                    LabeledContent("Prüfungen", value: "\(stats.total)")
                    LabeledContent("iO", value: "\(stats.io)")
                    LabeledContent("niO", value: "\(stats.nio)")
                    LabeledContent("niO-Quote", value: String(format: "%.1f %%", stats.nioRate * 100))
                    if let mean = stats.durationMean {
                        LabeledContent("Prüfzeit Ø", value: "\(mean) ms")
                    }
                    if let lo = stats.durationMin, let hi = stats.durationMax {
                        LabeledContent("Prüfzeit kürzeste / längste", value: "\(lo) / \(hi) ms")
                    }
                    if let since = stats.since {
                        LabeledContent("Seit", value: since.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text(programs.active?.name ?? "Statistik")
                }

                if history.records.count >= 2 {
                    Section {
                        Chart(buckets) { b in
                            BarMark(x: .value("Zeit", b.id), y: .value("niO-Quote", b.rate))
                                .foregroundStyle(.red.opacity(0.8))
                        }
                        .chartYAxisLabel("niO %")
                        .frame(height: 160)
                    } header: {
                        Text("Verlauf niO-Quote")
                    }

                    Section {
                        Chart(history.records) { r in
                            PointMark(x: .value("Zeit", r.date), y: .value("ms", r.durationMs))
                                .foregroundStyle(r.verdict.color)
                                .symbolSize(18)
                        }
                        .chartYAxisLabel("ms")
                        .frame(height: 160)
                    } header: {
                        Text("Prüfzeit je Prüfung")
                    } footer: {
                        Text("Der Verlauf stammt aus der Historie (\(history.records.count) Prüfungen, begrenzt durch den FIFO-Speicher). Grün = iO, rot = niO.")
                    }
                }

                Section {
                    Button("Statistik zurücksetzen", role: .destructive) { confirmReset = true }
                }
            }
            .navigationTitle("Statistik")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .confirmationDialog("Statistik dieses Programms zurücksetzen?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Zurücksetzen", role: .destructive) { model.resetStats() }
            }
        }
    }
}
