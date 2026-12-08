// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CorneViz",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "CorneVizCore", targets: ["CorneVizCore"]),
        .executable(name: "CorneViz", targets: ["CorneVizApp"]),
        .executable(name: "CorneVizTests", targets: ["CorneVizCoreTests"])
    ],
    targets: [
        .target(
            name: "CorneVizCore",
            path: "Sources/CorneVizCore"
        ),
        .executableTarget(
            name: "CorneVizApp",
            dependencies: ["CorneVizCore"],
            path: "Sources/CorneVizApp",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "CorneVizCoreTests",
            dependencies: ["CorneVizCore"],
            path: "Tests/CorneVizCoreTests"
        )
    ]
)
