// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RGNodeManager",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "RGNodeManager", targets: ["RGNodeManager"])],
    targets: [
        .executableTarget(name: "RGNodeManager"),
        .testTarget(name: "RGNodeManagerTests", dependencies: ["RGNodeManager"]),
    ]
)
