// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PocketshellCore",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "PocketshellCore",
            targets: ["PocketshellCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", .upToNextMajor(from: "1.21.0")),
        .package(url: "https://github.com/orlandos-nl/Citadel", .upToNextMajor(from: "0.12.1"))
    ],
    targets: [
        .target(
            name: "PocketshellCore",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Citadel", package: "Citadel")
            ]
        ),
        .testTarget(
            name: "PocketshellCoreTests",
            dependencies: [
                "PocketshellCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Citadel", package: "Citadel")
            ]
        )
    ]
)
