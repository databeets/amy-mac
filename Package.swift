// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AmyMac",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AmyCore", targets: ["AmyCore"]),
        .executable(name: "Amy", targets: ["AmyApp"]),
    ],
    targets: [
        .target(name: "AmyCore"),
        .executableTarget(
            name: "AmyApp",
            dependencies: ["AmyCore"]
        ),
        .testTarget(
            name: "AmyCoreTests",
            dependencies: ["AmyCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
