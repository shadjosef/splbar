// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SPLBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SPLBarCore", targets: ["SPLBarCore"]),
        .executable(name: "SPLBar", targets: ["SPLBarApp"])
    ],
    targets: [
        .target(
            name: "SPLBarCore",
            path: "Sources/SPLBarCore"
        ),
        .executableTarget(
            name: "SPLBarApp",
            dependencies: ["SPLBarCore"],
            path: "Sources/SPLBarApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "SPLBarCoreTests",
            dependencies: ["SPLBarCore"],
            path: "Tests/SPLBarCoreTests"
        )
    ]
)
