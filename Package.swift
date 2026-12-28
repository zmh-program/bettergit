// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "bettergit",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "bettergit", targets: ["BetterGitCLI"])],
    targets: [
        .target(name: "BetterGitCore"),
        .executableTarget(name: "BetterGitApp", dependencies: ["BetterGitCore"]),
        .executableTarget(name: "BetterGitCLI", dependencies: ["BetterGitCore"]),
        .testTarget(name: "BetterGitCoreTests", dependencies: ["BetterGitCore"]),
        .testTarget(name: "BetterGitAppTests", dependencies: ["BetterGitApp", "BetterGitCore"]),
    ]
)
