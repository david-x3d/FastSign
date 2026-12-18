import Foundation

/// Pre-loaded certificate folders (Engine/BundledCertificates.swift): repos.txt parsing and folder reading.
func bundledChecks() {
    let links = BundledCertificates.repoLinks("""
    # my repos
    https://example.com/repo.json

    http://insecure.example.com/repo.json
    not a link
      https://Example.com/two.json  
    https://example.com/repo.json
    """)
    check(links.map(\.absoluteString) == ["https://example.com/repo.json", "https://Example.com/two.json"],
          "repos.txt: https only, comments and duplicates skipped, lines trimmed")
    let many = (1...20).map { "https://r\($0).example.com/repo.json" }.joined(separator: "\r\n")
    check(BundledCertificates.repoLinks(many).count == BundledCertificates.maxRepos, "repos.txt: capped, CRLF lines read")

    let fm = FileManager.default
    let app = fm.temporaryDirectory.appendingPathComponent("bundled-\(UUID().uuidString).app")
    defer { try? fm.removeItem(at: app) }
    func write(_ path: String, _ text: String) {
        let url = app.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }
    write("signing-assets/Jane/cert.p12", "p12")
    write("signing-assets/Jane/cert.mobileprovision", "profile")
    write("signing-assets/Jane/cert.txt", "secret\n")
    write("signing-assets/Jane/repos.txt", "https://example.com/repo.json\n")
    write("signing-assets/OnlyRepos/repos.txt", "https://example.com/other.json")
    write("signing-assets/Empty/readme.txt", "nothing here")

    let groups = BundledCertificates.groups(in: app)
    check(groups.map(\.name) == ["Jane", "OnlyRepos"], "folders with a certificate or repos count, others don't")
    if let jane = groups.first(where: { $0.name == "Jane" }) {
        check(jane.hasCertificate && !jane.files.contains { $0.lastPathComponent == "repos.txt" },
              "repos.txt stays out of the certificate import")
        check(jane.repos.map(\.absoluteString) == ["https://example.com/repo.json"], "repos read beside the certificate")
        check(jane.passwords.first == "secret\n" && jane.passwords.contains("secret"), "cert.txt read as written and trimmed")
        let before = jane.fingerprint
        write("signing-assets/Jane/repos.txt", "https://example.com/new.json\n")
        let after = BundledCertificates.groups(in: app).first { $0.name == "Jane" }?.fingerprint
        check(after != nil && after != before, "a changed repos.txt is a new folder to import")
    } else { check(false, "Jane folder read") }
    if let only = groups.first(where: { $0.name == "OnlyRepos" }) {
        check(!only.hasCertificate && only.files.isEmpty && only.repos.count == 1, "a repos-only folder adds repos, no certificate")
    }
}
