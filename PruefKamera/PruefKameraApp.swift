import SwiftUI

@main
struct PruefKameraApp: App {
    @StateObject private var camera: CameraModel
    @StateObject private var classifier: Classifier
    @StateObject private var history: HistoryStore
    @StateObject private var model: AppModel

    init() {
        AppSettings.registerDefaults()
        let camera = CameraModel()
        let classifier = Classifier()
        let history = HistoryStore()
        _camera = StateObject(wrappedValue: camera)
        _classifier = StateObject(wrappedValue: classifier)
        _history = StateObject(wrappedValue: history)
        _model = StateObject(wrappedValue: AppModel(camera: camera, classifier: classifier, history: history))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(camera)
                .environmentObject(classifier)
                .environmentObject(history)
                .environmentObject(model)
        }
    }
}
