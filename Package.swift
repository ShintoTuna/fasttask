// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FastTask",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "FastTask"),
        .testTarget(name: "FastTaskTests", dependencies: ["FastTask"])
    ]
)
