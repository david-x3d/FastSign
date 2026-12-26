// swift-tools-version: 6.0
// Tests for Latest: order, days, duplicates, pages, and whether it's fast enough. Links to the app's own code.
import PackageDescription

let package = Package(name: "latest-linux", targets: [.executableTarget(name: "latestcheck")])
