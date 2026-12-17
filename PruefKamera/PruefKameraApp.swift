import SwiftUI

@main
struct PruefKameraApp: App {
    @StateObject private var camera: CameraModel
    @StateObject private var classifier: Classifier
    @StateObject private var history: HistoryStore
    @StateObject private var roi: ROIStore
    @StateObject private var trainer: Trainer
    @StateObject private var model: AppModel

    init() {
        AppSettings.registerDefaults()
        let camera = CameraModel()
        let classifier = Classifier()
        let history = HistoryStore()
        let roi = ROIStore()
        _roi = StateObject(wrappedValue: roi)
        let trainer = Trainer()
        _trainer = StateObject(wrappedValue: trainer)
        _camera = StateObject(wrappedValue: camera)
        _classifier = StateObject(wrappedValue: classifier)
        _history = StateObject(wrappedValue: history)
        _model = StateObject(wrappedValue: AppModel(camera: camera, classifier: classifier, history: history, roi: roi, trainer: trainer))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(camera)
                .environmentObject(classifier)
                .environmentObject(history)
                .environmentObject(roi)
                .environmentObject(trainer)
                .environmentObject(model)
        }
    }
}
