// swift-tools-version: 6.0
// Linux checks for the app page action rule (Open, Reinstall, Update, safe fallback for uncertain identity).
// Run tools/action-linux/run. App source is symlinked in (Sources/actioncheck).
import PackageDescription

let package = Package(
    name: "action-linux",
    targets: [
        .executableTarget(name: "actioncheck"),
    ]
)
