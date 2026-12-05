// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Snapping",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "SkyLightBridge",
            path: "Sources/SkyLightBridge",
            linkerSettings: [.linkedFramework("Foundation")]
        ),
        .executableTarget(
            name: "Snapping",
            dependencies: ["SkyLightBridge"],
            path: "Sources/Snapping"
        ),
        .testTarget(
            name: "SnappingTests",
            dependencies: ["Snapping"],
            path: "Tests/SnappingTests"
        )
    ]
)
