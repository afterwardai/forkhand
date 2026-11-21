// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "forkhand",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "forkhand", targets: ["Forkhand"]),
        .library(name: "ForkhandCore", targets: ["ForkhandCore"]),
    ],
    dependencies: [
        // Auto-update. Used only when the build is given a feed and a key (see Sources/Forkhand/Updates.swift).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.4"),
    ],
    targets: [
        .target(name: "ForkhandCore"),
        .executableTarget(
            name: "Forkhand",
            dependencies: ["ForkhandCore", .product(name: "Sparkle", package: "Sparkle")],
            // scripts/bundle.sh puts Sparkle.framework in Contents/Frameworks, next to the binary's Contents/MacOS.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "ForkhandCoreTests", dependencies: ["ForkhandCore"]),
    ]
)
