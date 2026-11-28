// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Snapping",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Snapping",
            path: "Sources/Snapping"
        ),
        .testTarget(
            name: "SnappingTests",
            dependencies: ["Snapping"],
            path: "Tests/SnappingTests"
        )
    ]
)
