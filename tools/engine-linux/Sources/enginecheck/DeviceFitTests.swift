import Foundation

/// C5: an app that can't install on this kind of device is caught before signing (AppInspector.deviceFit).
func runDeviceFitTests(_ t: TestRun, work: URL) throws {
    typealias A = AppInspector
    // Reading the keys, in every shape seen in real Info.plists.
    t.check(A.deviceFamily(["UIDeviceFamily": [1, 2]]) == [1, 2], "C5: family array")
    t.check(A.deviceFamily(["UIDeviceFamily": 2]) == [2], "C5: family single number")
    t.check(A.deviceFamily(["UIDeviceFamily": ["1"]]) == [1], "C5: family as strings")
    t.check(A.deviceFamily([:]) == nil, "C5: no family is unknown")
    t.check(A.requiredCapabilities(["UIRequiredDeviceCapabilities": ["telephony", "arm64"]]) == ["arm64", "telephony"], "C5: capabilities array")
    t.check(A.requiredCapabilities(["UIRequiredDeviceCapabilities": ["gps": true, "nfc": false]]) == ["gps"],
            "C5: capabilities dictionary keeps only the required ones")

    // Deciding.
    t.check(A.deviceFit(family: [2], capabilities: nil, isPad: false)?.blocker == true, "C5: iPad-only app on an iPhone is refused")
    t.check(A.deviceFit(family: [2], capabilities: nil, isPad: true) == nil, "C5: iPad-only app on an iPad is fine")
    t.check(A.deviceFit(family: [1], capabilities: nil, isPad: true) == nil, "C5: iPhone app on an iPad runs in compatibility mode")
    t.check(A.deviceFit(family: [3], capabilities: nil, isPad: false)?.value == "Not for iOS", "C5: tvOS-only family refused")
    t.check(A.deviceFit(family: nil, capabilities: nil, isPad: false) == nil, "C5: unknown family is no blocker")
    t.check(A.deviceFit(family: [1, 2], capabilities: ["armv7", "arm64"], isPad: false) == nil, "C5: armv7 listed by a 64-bit app is fine")
    let pad = A.deviceFit(family: [1, 2], capabilities: ["telephony", "gps"], isPad: true)
    t.check(pad?.blocker == false && pad?.detail == "This app says it needs a phone line and GPS, which this iPad doesn't have, so iOS may refuse it.",
            "C5: phone-only capabilities on an iPad warn", pad?.detail ?? "nil")
    t.check(A.deviceFit(family: [1, 2], capabilities: ["telephony"], isPad: false) == nil, "C5: telephony on an iPhone is fine")
    t.check(A.deviceFit(family: [1, 2], capabilities: nil, arm64: false, isPad: false)?.value == "32-bit only", "C5: 32-bit only executable refused")
    t.check(A.deviceFit(family: [1, 2], capabilities: nil, arm64: true, isPad: false) == nil, "C5: arm64 executable fine")
    let copy = [A.deviceFit(family: nil, capabilities: nil, arm64: false, isPad: true), A.deviceFit(family: [2], capabilities: nil, isPad: false), A.deviceFit(family: [7], capabilities: nil, isPad: false), pad]
        .compactMap { $0 }.map { $0.value + $0.detail }.joined()
    t.check(!copy.contains("\u{2014}") && !copy.contains("\u{2013}"), "C5: no dashes in the copy")

    // The inspector fills the new fields from a real bundle.
    let app = work.appendingPathComponent("c5/Pad.app")
    try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
    try writePlist(["CFBundleIdentifier": "com.fastsign.pad", "CFBundleExecutable": "Pad", "UIDeviceFamily": [2],
                    "UIRequiredDeviceCapabilities": ["arm64": true, "telephony": true]], app.appendingPathComponent("Info.plist"), .binary)
    try Data(repeating: 0, count: 64).write(to: app.appendingPathComponent("Pad"))
    let insp = try A.inspect(app: app)
    t.check(insp.deviceFamily == [2] && insp.requiredCapabilities == ["arm64", "telephony"], "C5: inspector reads family and capabilities",
            "\(String(describing: insp.deviceFamily)) \(String(describing: insp.requiredCapabilities))")
    t.check(insp.arm64 == nil, "C5: no Mach-O, architecture unknown (never a refusal)")
    try Data(synthMachO()).write(to: app.appendingPathComponent("Pad"))
    t.check(try A.inspect(app: app).arm64 == true, "C5: arm64 executable read as 64-bit")
    try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
}
