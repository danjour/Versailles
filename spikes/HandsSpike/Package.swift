// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HandsSpike",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "hands-spike", targets: ["HandsSpike"])
    ],
    targets: [
        .executableTarget(
            name: "HandsSpike",
            path: "Sources/HandsSpike",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
            ]
        )
    ]
)
