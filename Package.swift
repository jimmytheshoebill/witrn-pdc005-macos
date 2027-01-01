// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "witrn-pdc005",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PDC005Core"),
        .executableTarget(name: "pdc005", dependencies: ["PDC005Core"]),
        .executableTarget(name: "PDC005App", dependencies: ["PDC005Core"]),
        .testTarget(name: "PDC005CoreTests", dependencies: ["PDC005Core"]),
    ],
    swiftLanguageModes: [.v5]
)
