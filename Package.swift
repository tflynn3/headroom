// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Headroom",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "HeadroomCore"),
        .executableTarget(name: "HeadroomApp", dependencies: ["HeadroomCore"], resources: [.copy("Icons")]),
        .executableTarget(name: "headroom-cli", dependencies: ["HeadroomCore"]),
        .testTarget(name: "HeadroomCoreTests", dependencies: ["HeadroomCore"]),
    ],
    swiftLanguageModes: [.v5]
)
