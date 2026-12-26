// swift-tools-version: 6.0
// Runs the app's real signing code on Linux.
// scripts/build-openssl.sh --host   (once)
// tools/engine-linux/run
import PackageDescription

let ossl = Context.packageDirectory + "/../../.ios-cache/openssl-host/out"

let package = Package(
    name: "engine-linux",
    targets: [
        .target(
            name: "ZSign",
            exclude: ["upstream/LICENSE", "PATCHES.md"],
            cSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .unsafeFlags(["-I", ossl + "/include", "-w", "-O2"]),   // as the app does
            ],
            cxxSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .define("ZSIGN_VERSION", to: "1.1.3-fastsign"),
                .unsafeFlags(["-I", ossl + "/include", "-w", "-O2"]),   // as the app does
            ],
            linkerSettings: [
                .unsafeFlags([ossl + "/lib/libcrypto.a"]),
                .linkedLibrary("z"),
                .linkedLibrary("dl"),
                .linkedLibrary("pthread"),
            ]
        ),
        .target(
            name: "Burrow",
            exclude: [".github", "docs", "tests", "tools", "LICENSE", "Makefile", "NOTICE", "README.md"],
            sources: ["src"],
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I", ossl + "/include", "-O2"])]
        ),
        .executableTarget(name: "enginecheck", dependencies: ["Burrow", "ZSign"]),
    ],
    cxxLanguageStandard: .cxx17
)
