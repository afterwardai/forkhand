// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BetterGit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BetterGit", targets: ["BetterGit"]),
        .library(name: "BetterGitCore", targets: ["BetterGitCore"]),
    ],
    targets: [
        .target(name: "BetterGitCore"),
        .executableTarget(name: "BetterGit", dependencies: ["BetterGitCore"]),
        .testTarget(name: "BetterGitCoreTests", dependencies: ["BetterGitCore"]),
    ]
)
