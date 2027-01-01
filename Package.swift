// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Padlock",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PadlockCore"),
        .executableTarget(name: "Padlock", dependencies: ["PadlockCore"]),
        .testTarget(name: "PadlockCoreTests", dependencies: ["PadlockCore"]),
    ]
)
