// swift-tools-version: 6.0
// Linux checks for the Configure build picker choices: real ConfigureChoices from ConfigurePage.swift,
// compiled with model inputs in place of SwiftUI. Run tools/picker-linux/run.
import PackageDescription

let package = Package(
    name: "picker-linux",
    targets: [
        .executableTarget(name: "pickercheck"),
    ]
)
