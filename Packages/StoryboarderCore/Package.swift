// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "StoryboarderCore",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "StoryboardKit", targets: ["StoryboardKit"]),
        .library(name: "BrushEngine", targets: ["BrushEngine"]),
        .library(name: "ExportKit", targets: ["ExportKit"]),
        .library(name: "ShotKit", targets: ["ShotKit"]),
    ],
    targets: [
        .target(name: "StoryboardKit"),
        .target(
            name: "BrushEngine",
            dependencies: ["StoryboardKit"],
            resources: [.copy("Resources/Brushes"), .process("Shaders")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .target(name: "ExportKit", dependencies: ["StoryboardKit"], resources: [.copy("Resources/Fonts")]),
        .target(name: "ShotKit", dependencies: ["StoryboardKit"]),
        .testTarget(
            name: "StoryboardKitTests",
            dependencies: ["StoryboardKit"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "BrushEngineTests", dependencies: ["BrushEngine"]),
        .testTarget(name: "ShotKitTests", dependencies: ["ShotKit"]),
        .testTarget(name: "ExportKitTests", dependencies: ["ExportKit", "StoryboardKit"]),
    ]
)
