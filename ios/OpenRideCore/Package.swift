// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OpenRideCore",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenRideCore",
            targets: ["OpenRideCore"]
        )
    ],
    targets: [
        .target(
            name: "OpenRideCore",
            path: "Sources/OpenRideCore"
        ),
        .testTarget(
            name: "OpenRideCoreTests",
            dependencies: ["OpenRideCore"],
            path: "Tests/OpenRideCoreTests"
        )
    ]
)
