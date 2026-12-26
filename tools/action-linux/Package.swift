// swift-tools-version: 6.0
// Tests for the button on the app page: does it say Open, Reinstall or Update, and is this build the app you have? Run
// it with tools/action-linux/run. Sources/actioncheck links to the app's own code. There's no CryptoKit on Linux, so it
// uses swift-crypto.
import PackageDescription

let package = Package(
    name: "action-linux",
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .executableTarget(name: "actioncheck", dependencies: [
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
    ]
)
