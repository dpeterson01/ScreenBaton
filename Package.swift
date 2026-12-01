// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScreenBaton",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ScreenBaton"),
        .testTarget(name: "ScreenBatonTests", dependencies: ["ScreenBaton"]),
    ]
)
