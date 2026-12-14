// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LocalhostControlCenter",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "LocalhostControlCenter", targets: ["LocalhostControlCenter"]),
        .library(name: "LCCCore", targets: ["LCCCore"])
    ],
    targets: [
        .target(
            name: "LCCCore",
            path: "Sources/LCCCore"
        ),
        .executableTarget(
            name: "LocalhostControlCenter",
            dependencies: ["LCCCore"],
            path: "Sources/LocalhostControlCenter"
        ),
        .testTarget(
            name: "LCCCoreTests",
            dependencies: ["LCCCore"],
            path: "Tests/LCCCoreTests"
        ),
        .testTarget(
            name: "LocalhostControlCenterTests",
            dependencies: ["LocalhostControlCenter", "LCCCore"]
        )
    ],
    swiftLanguageVersions: [.v5]
)
