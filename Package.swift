// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Aurafall",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8"),
        .package(url: "https://github.com/n0-computer/iroh-ffi.git", exact: "2.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "Aurafall",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), .product(name: "IrohLib", package: "iroh-ffi")],
            path: "Sources/Aurafall",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "AurafallTests", dependencies: ["Aurafall"], path: "Tests/AurafallTests"),
    ]
)
