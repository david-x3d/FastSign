// swift-tools-version: 6.0
// Tests for the names we show for tweaks. Run it with tools/tweakname-linux/run.
import PackageDescription

let package = Package(
    name: "tweakname-linux",
    targets: [
        .executableTarget(name: "tweaknamecheck"),
    ]
)
