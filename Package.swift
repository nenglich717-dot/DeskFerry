// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "Suihang", platforms: [.macOS(.v14)], targets: [
    .target(name: "LinkCore"),
    .target(name: "VirtualSupport"),
    .executableTarget(name: "Suihang", dependencies: ["LinkCore", "VirtualSupport"]),
    .testTarget(name: "LinkCoreTests", dependencies: ["LinkCore"])
])
