// swift-tools-version: 6.0
import PackageDescription

var targets: [Target] = [
    .target(name: "VersaillesCore", path: "Sources/VersaillesCore"),
    .target(name: "VersaillesProviders", dependencies: ["VersaillesCore"], path: "Sources/VersaillesProviders"),
    .target(name: "VersaillesPlatform", dependencies: ["VersaillesCore"], path: "Sources/VersaillesPlatform"),
    .executableTarget(name: "versailles-mcp", dependencies: ["VersaillesCore", "VersaillesProviders"], path: "Sources/versailles-mcp"),
]

#if os(macOS)
targets += [
    .target(name: "VersaillesMac", dependencies: ["VersaillesPlatform", "VersaillesCore"], path: "Sources/VersaillesMac"),
    .executableTarget(name: "VersaillesApp", dependencies: ["VersaillesMac", "VersaillesProviders", "VersaillesCore"], path: "Sources/VersaillesApp"),
]
#endif

let package = Package(
    name: "Versailles",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "versailles-mcp", targets: ["versailles-mcp"]),
        .library(name: "VersaillesCore", targets: ["VersaillesCore"]),
        .library(name: "VersaillesProviders", targets: ["VersaillesProviders"]),
        .library(name: "VersaillesPlatform", targets: ["VersaillesPlatform"]),
    ],
    targets: targets
)

#if os(macOS)
package.products += [
    .library(name: "VersaillesMac", targets: ["VersaillesMac"]),
    .executable(name: "VersaillesApp", targets: ["VersaillesApp"]),
]
#endif
