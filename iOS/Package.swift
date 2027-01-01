// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PocketCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    targets: [
        .target(name: "PocketCore", path: "Sources/Core"),
        .testTarget(name: "PocketTests", dependencies: ["PocketCore"], path: "Tests"),
    ]
)
