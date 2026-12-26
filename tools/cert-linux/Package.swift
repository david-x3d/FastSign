// swift-tools-version: 6.0
// Tests for adding a certificate, with ones made up on the spot.
// scripts/build-openssl.sh --host   (once)
// tools/cert-linux/run
import PackageDescription

let ossl = Context.packageDirectory + "/../../.ios-cache/openssl-host/out"

let package = Package(
    name: "cert-linux",
    targets: [
        .target(
            name: "ZSign",
            exclude: ["upstream/LICENSE", "PATCHES.md"],
            cSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .unsafeFlags(["-I", ossl + "/include", "-w"]),
            ],
            cxxSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .define("ZSIGN_VERSION", to: "1.1.3-fastsign"),
                .unsafeFlags(["-I", ossl + "/include", "-w"]),
            ],
            linkerSettings: [
                .unsafeFlags([ossl + "/lib/libcrypto.a"]),
                .linkedLibrary("z"),
                .linkedLibrary("dl"),
                .linkedLibrary("pthread"),
            ]
        ),
        .executableTarget(name: "certcheck", dependencies: ["ZSign"]),
    ],
    cxxLanguageStandard: .cxx17
)
