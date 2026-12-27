// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vision",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Vision",
            path: "Sources/Vision",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "VisionTests",
            dependencies: ["Vision"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
