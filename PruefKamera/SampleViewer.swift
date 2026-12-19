import SwiftUI

/// Angelernte Bilder groß ansehen und durchblättern (neuestes zuerst, wie in der Leiste).
struct SampleViewer: View {
    @EnvironmentObject private var classifier: Classifier
    @EnvironmentObject private var trainer: Trainer
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID
    @State private var confirmDelete = false

    init(start: UUID) {
        _selection = State(initialValue: start)
    }

    private var list: [SampleInfo] { Array(classifier.samples.reversed()) }

    var body: some View {
        let list = self.list
        let index = list.firstIndex { $0.id == selection }
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(list) { sample in
                    SamplePage(url: imageURL(sample), sample: sample)
                        .tag(sample.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color.black)
            .navigationTitle(index.map { "\(list[$0].label.rawValue) · \($0 + 1) / \(list.count)" } ?? "Angelernt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Löschen", role: .destructive) { confirmDelete = true }
                        // Während des Trainings liest Create ML die Bilddateien.
                        .disabled(index == nil || trainer.isTraining)
                }
            }
            .confirmationDialog("Dieses angelernte Bild löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { deleteCurrent() }
            }
            .onChange(of: classifier.samples.count) { _, count in
                if count == 0 { dismiss() }
            }
        }
    }

    /// Großes Bild, falls vorhanden (ab 0.5), sonst das Vorschaubild.
    private func imageURL(_ sample: SampleInfo) -> URL {
        let large = classifier.trainingImageURL(sample)
        return FileManager.default.fileExists(atPath: large.path) ? large : classifier.thumbnailURL(sample)
    }

    private func deleteCurrent() {
        let list = self.list
        guard let i = list.firstIndex(where: { $0.id == selection }) else { return }
        let sample = list[i]
        // Danach das nächste (ältere) Bild zeigen, am Ende das vorherige.
        if list.count > 1 {
            selection = list[i + 1 < list.count ? i + 1 : i - 1].id
        }
        classifier.remove(sample)
    }
}

private struct SamplePage: View {
    let url: URL
    let sample: SampleInfo

    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            if let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay(alignment: .topLeading) {
                        Text(sample.label.rawValue)
                            .font(.headline)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(sample.label.color, in: Capsule())
                            .foregroundStyle(.white)
                            .padding(8)
                    }
            } else {
                ContentUnavailableView("Bild nicht gefunden", systemImage: "photo")
            }
            Text(sample.created, format: .dateTime.day().month().year().hour().minute().second())
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }
}
