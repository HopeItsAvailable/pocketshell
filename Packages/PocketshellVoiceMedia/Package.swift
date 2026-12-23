// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PocketshellVoiceMedia",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "PocketshellVoiceMedia",
            targets: ["PocketshellVoiceMedia"]
        )
    ],
    targets: [
        .target(
            name: "PocketshellVoiceMedia",
            path: "Sources/PocketshellVoiceMedia"
        ),
        .testTarget(
            name: "PocketshellVoiceMediaTests",
            dependencies: ["PocketshellVoiceMedia"],
            path: "Tests/PocketshellVoiceMediaTests"
        )
    ]
)
