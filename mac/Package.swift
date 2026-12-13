// swift-tools-version: 6.2
// build.sh stages the two targets from an explicit source list.
import PackageDescription

let package = Package(
    name: "ProseBar",
    platforms: [.macOS(.v14)],
    dependencies: [
        // FluidAudio 0.18.7. Include ASR only, without TTS, diarization or text normalization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git",
                 revision: "a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb", traits: [])
    ],
    targets: [
        .target(name: "ClientBoundary"),
        .executableTarget(name: "ProseBar", dependencies: [
            "ClientBoundary", .product(name: "FluidAudio", package: "FluidAudio")
        ])
    ],
    swiftLanguageModes: [.v5]
)
