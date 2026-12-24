// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Freefall",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Freefall",
            path: "Sources/Freefall",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "FreefallTests", dependencies: ["Freefall"], path: "Tests/FreefallTests"),
    ]
)
