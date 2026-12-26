// swift-tools-version: 6.0
// Tests for sources you add yourself: links, limits, reading them, and where their apps show up. Run it with
// tools/sources-linux/run. Sources/sourcecheck links to the app's own code. There's no CryptoKit on Linux, so it uses
// swift-crypto.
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
