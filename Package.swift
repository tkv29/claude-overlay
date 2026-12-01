// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClaudeOverlay",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ClaudeOverlay",
            path: "Sources/ClaudeOverlay",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        )
    ]
)
