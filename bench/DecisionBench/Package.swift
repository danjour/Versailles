// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DecisionBench",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "decision-bench", targets: ["DecisionBench"])
    ],
    targets: [
        .executableTarget(name: "DecisionBench", path: "Sources/DecisionBench")
    ]
)
