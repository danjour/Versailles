// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EyesSpike",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "eyes-spike", targets: ["EyesSpike"])
    ],
    targets: [
        .executableTarget(
            name: "EyesSpike",
            path: "Sources/EyesSpike",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        )
    ]
)
