// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "forkhand",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "forkhand", targets: ["Forkhand"]),
        .library(name: "ForkhandCore", targets: ["ForkhandCore"]),
    ],
    targets: [
        .target(name: "ForkhandCore"),
        .executableTarget(name: "Forkhand", dependencies: ["ForkhandCore"]),
        .testTarget(name: "ForkhandCoreTests", dependencies: ["ForkhandCore"]),
    ]
)
