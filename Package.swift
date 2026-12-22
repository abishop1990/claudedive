// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Claudedive",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClaudediveCore"),
        .executableTarget(name: "Claudedive", dependencies: ["ClaudediveCore"]),
        // XCTest is not available with the Command Line Tools alone, so checks are a plain executable.
        .executableTarget(name: "claudedive-check", dependencies: ["ClaudediveCore"]),
    ]
)
