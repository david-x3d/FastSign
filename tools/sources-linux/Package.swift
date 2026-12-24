// swift-tools-version: 6.0
// Linux tests for user-added AltStore sources: links, limits, the tolerant parser and how source
// builds group with the catalogue. Just run tools/sources-linux/run. App sources are symlinked in
// (Sources/sourcecheck); CryptoKit is swift-crypto here (CatalogueBuild.swift needs FeedModel.swift, which needs it).
import PackageDescription

let package = Package(
    name: "sources-linux",
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .executableTarget(name: "sourcecheck", dependencies: [
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
    ]
)
