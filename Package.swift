// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PromptCam",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PromptCam",
            path: "Sources/PromptCam",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        )
    ],
    swiftLanguageModes: [.v5]
)
