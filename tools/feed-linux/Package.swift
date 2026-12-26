// swift-tools-version: 6.0
// Tests for the catalogue: builds, groups, versions and search. Sources/feedcheck links to the app's own code.
import PackageDescription

let package = Package(
    name: "feed-linux",
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .executableTarget(name: "feedcheck", dependencies: [
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
    ]
)
