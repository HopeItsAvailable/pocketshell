// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PocketshellUI",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "PocketshellUI",
            targets: ["PocketshellUI"]
        )
    ],
    targets: [
        .target(
            name: "PocketshellUI",
            path: "Sources/PocketshellUI"
        ),
        .testTarget(
            name: "PocketshellUITests",
            dependencies: ["PocketshellUI"],
            path: "Tests/PocketshellUITests"
        )
    ]
)
