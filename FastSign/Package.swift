// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FastSign",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // An xtool project should contain exactly one library product,
        // representing the main app.
        .library(
            name: "FastSign",
            targets: ["FastSign"]
        ),
    ],
    targets: [
        .target(
            name: "FastSign",
            resources: [.process("Assets")]
        ),
    ]
)
