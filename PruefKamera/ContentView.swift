import SwiftUI

/// Startbildschirm der ersten Version: zeigt das Live-Kamerabild und die Versionsnummer.
/// So lässt sich prüfen, ob Build, Installation und Kamerazugriff funktionieren.
struct ContentView: View {
    @StateObject private var camera = CameraModel()

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (Build \(build))"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("PrüfKamera")
                    .font(.title2.bold())
                Spacer()
                Text(versionText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()

            CameraPreview(session: camera.session)
                .background(Color.black)

            Text(camera.status)
                .font(.callout)
                .frame(maxWidth: .infinity)
                .padding()
        }
        .onAppear {
            // Im Prüfbetrieb soll das Display nie ausgehen.
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start()
        }
    }
}
