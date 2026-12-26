// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RemoteEverything",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(name: "RemoteEverything", targets: ["RemoteEverything"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "RemoteEverything",
            path: "RemoteEverything",
            exclude: ["Resources/Info.plist", "App/RemoteEverythingApp.swift"],
            sources: ["App", "Core"],
            resources: [
                .process("Resources/Localizable.xcstrings"),
                .process("Resources/FirstPaint.js"),
            ]
        ),
        .testTarget(
            name: "RemoteEverythingTests",
            dependencies: ["RemoteEverything"],
            path: "RemoteEverythingTests"
        ),
    ]
)
