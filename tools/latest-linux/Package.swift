// swift-tools-version: 6.0
// Linux checks for the latest timeline engine: ordering, day groups, dedupe, paging, bounded prefetch,
// 16k synthetic performance and boundaries. Run tools/latest-linux/run.
import PackageDescription

let package = Package(
    name: "latest-linux",
    targets: [
        .executableTarget(name: "latestcheck"),
    ]
)
