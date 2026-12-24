// swift-tools-version: 6.0
// Linux harness: runs FastSign's real Swift signing pipeline (plan, sign, verify, zip) against host OpenSSL.
//   scripts/build-openssl.sh --host   (once)
//   bin/ios 'cd /work/tools/engine-linux && swift run -c release --scratch-path /work/.ios-cache/engine-linux enginecheck <args>'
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
            dependencies: ["ZSign"],
            cxxSettings: [
                .headerSearchPath("../ZSign/upstream"),
                .headerSearchPath("../ZSign/upstream/common"),
                .unsafeFlags(["-I", ossl + "/include", "-O2"]),
            ]
        ),
        .executableTarget(name: "enginecheck", dependencies: ["Burrow", "ZSign"]),
    ],
    cxxLanguageStandard: .cxx17
)
