// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SkyCurrent",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "SkyCurrent", targets: ["SkyCurrent"])
    ],
    targets: [
        .executableTarget(
            name: "SkyCurrent",
            path: "Sources/SkyCurrent"
        ),
        .testTarget(
            name: "SkyCurrentTests",
            dependencies: ["SkyCurrent"],
            path: "Tests/SkyCurrentTests"
        )
    ]
)
