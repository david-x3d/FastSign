// swift-tools-version: 6.0
// Linux checks for the app page action: the rule itself (Open, Reinstall, Update, safe fallback for uncertain
// identity) and which installed app a catalogue build is.
// Run tools/action-linux/run. App source is symlinked in (Sources/actioncheck); CryptoKit is swift-crypto here
// (CatalogueBuild.swift needs FeedModel.swift, which needs it).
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
