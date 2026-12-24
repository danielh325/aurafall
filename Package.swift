// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Aurafall",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Aurafall",
            path: "Sources/Aurafall",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "AurafallTests", dependencies: ["Aurafall"], path: "Tests/AurafallTests"),
    ]
)
