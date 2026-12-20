// swift-tools-version: 6.0
// Linux checks for tweak display names: real TweakDisplayName from the app, compiled on its own.
// Run tools/tweakname-linux/run.
import PackageDescription

let package = Package(
    name: "tweakname-linux",
    targets: [
        .executableTarget(name: "tweaknamecheck"),
    ]
)
