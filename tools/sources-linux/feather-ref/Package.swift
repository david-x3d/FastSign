// swift-tools-version: 6.0
// `run real` copies this to .ios-cache/feather-ref, next to Feather's own code. Swift 5 mode, because that's what
// Feather's written for.
import PackageDescription

let package = Package(
    name: "feather-ref",
    targets: [.executableTarget(name: "featherref", swiftSettings: [.swiftLanguageMode(.v5)])]
)
