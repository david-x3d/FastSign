// swift-tools-version: 6.0
// The catalogue: rows into builds and groups, versions, search. App sources are symlinked in (Sources/feedcheck).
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
