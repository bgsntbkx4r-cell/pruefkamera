// swift-tools-version:5.9
// Swift Package nur für den Vergleichstest auf macOS. Die iPhone-App wird weiterhin über project.yml gebaut.
import PackageDescription

let package = Package(
    name: "PruefKameraBenchmark",
    platforms: [.macOS(.v14)],
    targets: [
        // Dieselbe Prüf-Logik wie in der App.
        .target(name: "PruefCore", path: "PruefKamera/Core"),
        .executableTarget(
            name: "mvtec-benchmark",
            dependencies: ["PruefCore"],
            path: "Benchmark/Sources/mvtec-benchmark"
        ),
    ]
)
