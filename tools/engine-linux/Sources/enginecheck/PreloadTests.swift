import Foundation

/// Pre-loaded setup.json (Engine/PreloadedSetup.swift) and its signing-assets folder (Engine/BundledCertificates.swift).
func runPreloadTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default

    let valid = PreloadedSetup.parse(#"{"version":1,"appearance":"light","installScreen":"ring","iconStyle":"glow"}"#)
    t.check(valid.reason == nil && valid.ignored.isEmpty
            && valid.patch.appearance == "light" && valid.patch.installStyle == "ring" && valid.patch.heroStyle == "glow",
            "setup: valid file reads every key", "\(valid)")

    let unknown = PreloadedSetup.parse(#"{"appearance":"dark","theme":"blue","extra":1}"#)
    t.check(unknown.reason == nil && unknown.patch.appearance == "dark" && unknown.ignored == ["extra", "theme"],
            "setup: unknown keys ignored and listed", "\(unknown)")

    let wrong = PreloadedSetup.parse(#"{"appearance":5,"installScreen":["ring"],"iconStyle":null}"#)
    t.check(wrong.reason == nil && wrong.patch.isEmpty && wrong.ignored == ["appearance", "iconStyle", "installScreen"],
            "setup: wrong types ignored and listed", "\(wrong)")

    let accent = PreloadedSetup.parse(#"{"version":1,"accent":"pink","startPage":"sources"}"#)
    t.check(accent.patch.accent == "pink" && accent.patch.startPage == "sources" && accent.ignored.isEmpty,
            "setup: accent and start page are read", "\(accent)")
    let mixed = PreloadedSetup.parse(#"{"appearance":"light","iconStyle":7}"#)
    t.check(mixed.reason == nil && mixed.patch.appearance == "light" && mixed.patch.heroStyle == nil
            && mixed.ignored == ["iconStyle"], "setup: a wrong type leaves the other keys", "\(mixed)")

    let bad = PreloadedSetup.parse("{not json")
    t.check(bad.patch.isEmpty && bad.reason != nil, "setup: bad JSON returns an empty patch and a reason", "\(bad)")

    let array = PreloadedSetup.parse(#"["appearance"]"#)
    t.check(array.patch.isEmpty && array.reason != nil, "setup: a non-object returns an empty patch and a reason", "\(array)")

    for badVersion in [#"{"version":2,"appearance":"light"}"#, #"{"version":"1","appearance":"light"}"#,
                       #"{"version":true,"appearance":"light"}"#] {
        let result = PreloadedSetup.parse(badVersion)
        t.check(result.patch.isEmpty && result.reason != nil, "setup: wrong version refused", "\(badVersion) -> \(result)")
    }

    let empty = PreloadedSetup.parse("{}")
    t.check(empty.reason == nil && empty.patch.isEmpty && empty.ignored.isEmpty, "setup: empty object is a no-op", "\(empty)")

    let root = work.appendingPathComponent("preload")
    try? fm.removeItem(at: root)
    let app = root.appendingPathComponent("App.app")
    func write(_ path: String, _ text: String) {
        let url = app.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }
    write("signing-assets/OnlySetup/setup.json", #"{"appearance":"light"}"#)
    write("signing-assets/Full/cert.p12", "p12")
    write("signing-assets/Full/cert.mobileprovision", "profile")
    write("signing-assets/Full/cert.txt", "secret\n")
    write("signing-assets/Full/repos.txt", "https://example.com/repo.json\n")
    write("signing-assets/Full/setup.json", #"{"iconStyle":"flat"}"#)

    let groups = BundledCertificates.groups(in: app)
    t.check(groups.map(\.name) == ["Full", "OnlySetup"], "setup: a folder with only setup.json counts, others unchanged", "\(groups.map(\.name))")
    if let only = groups.first(where: { $0.name == "OnlySetup" }) {
        t.check(!only.hasCertificate && only.files.isEmpty && only.repos.isEmpty && only.setup != nil,
                "setup: only setup.json adds no certificate or repos")
        t.check(only.setup.flatMap { PreloadedSetup.parse($0).patch.appearance } == "light", "setup: only folder carries its setup")
        let before = only.fingerprint
        write("signing-assets/OnlySetup/setup.json", #"{"appearance":"dark"}"#)
        let after = BundledCertificates.groups(in: app).first { $0.name == "OnlySetup" }?.fingerprint
        t.check(after != nil && after != before, "setup: changed setup.json is a new folder fingerprint")
    } else { t.check(false, "setup: only setup folder read") }
    if let full = groups.first(where: { $0.name == "Full" }) {
        let names = Set(full.files.map(\.lastPathComponent))
        t.check(full.hasCertificate && names == ["cert.p12", "cert.mobileprovision", "cert.txt"],
                "setup: cert folder keeps its certificate files and leaves setup.json out", "\(names)")
        t.check(full.repos.map(\.absoluteString) == ["https://example.com/repo.json"], "setup: repos read beside certificate and setup")
        t.check(full.setup.flatMap { PreloadedSetup.parse($0).patch.heroStyle } == "flat", "setup: cert folder carries its setup")
        t.check(full.passwords.first == "secret\n" && full.passwords.contains("secret"), "setup: cert.txt still read as written and trimmed")
    } else { t.check(false, "setup: cert folder read") }

    let sha = root.appendingPathComponent("sha/a")
    try fm.createDirectory(at: sha.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("bc".utf8).write(to: sha)
    t.check(BundledCertificates.fingerprint([sha]) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "setup: folder fingerprint stays SHA-256 of the file name and contents")
}
