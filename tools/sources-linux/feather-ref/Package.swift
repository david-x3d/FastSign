// swift-tools-version: 6.0
// Copied by tools/sources-linux/run real into .ios-cache/feather-ref with Feather's AltSourceKit sources beside
// main.swift and Shim.swift. Swift 5 mode: Feather's code is written for it.
import PackageDescription

let package = Package(
    name: "feather-ref",
    targets: [.executableTarget(name: "featherref", swiftSettings: [.swiftLanguageMode(.v5)])]
)
