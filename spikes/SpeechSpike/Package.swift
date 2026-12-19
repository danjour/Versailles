// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeechSpike",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "speech-spike", targets: ["speech-spike"]),
    ],
    targets: [
        .executableTarget(name: "speech-spike", path: "Sources/speech-spike"),
    ]
)
