import Foundation

/// What a seller put into this copy of FastSign: certificates, settings and repos, added on its first launch.
extension AppModel {
    func importBundled(_ groups: [BundledCertificates.Group], welcome: Bool) async {
        for group in groups where group.hasCertificate {
            let result = await engine.importCertificate(CertificateImportRequest(files: group.files, passwords: group.passwords))
            BundledCertificates.markSeen(group)
            switch result {
            case .ready(let cert, let report):
                FSLog.engine.notice("pre-loaded \(group.name, privacy: .public): \(report.outcome.rawValue, privacy: .public), \(report.alsoAdded.count) more, \(cert.kind.rawValue, privacy: .public)")
            case .choose:
                FSLog.engine.notice("pre-loaded \(group.name, privacy: .public): several certificates, none chosen")
            case .problem(let problem):
                FSLog.engine.error("pre-loaded \(group.name, privacy: .public): \(problem.kind.rawValue, privacy: .public)")
            }
        }
        for group in groups {
            if let setup = group.setup {
                let parsed = PreloadedSetup.parse(setup)
                let result = applyPreloadedSetup(parsed.patch)
                let ignored = parsed.ignored + result.ignored
                if let reason = parsed.reason {
                    FSLog.engine.notice("pre-loaded setup \(group.name, privacy: .public) skipped: \(reason, privacy: .public)")
                } else {
                    FSLog.engine.notice("pre-loaded setup \(group.name, privacy: .public): applied [\(result.applied.joined(separator: ", "), privacy: .public)] ignored [\(ignored.joined(separator: ", "), privacy: .public)]")
                }
            }
            BundledCertificates.markSeen(group)
        }
        if groups.contains(where: \.hasCertificate) {
            refreshEngine()
            if welcome && certificates.isEmpty && !prefs.skippedCertificate { showOnboarding = true }
        }
        await addBundledRepos(groups.flatMap(\.repos))
    }

    /// The settings a seller chose, under the names the setup file gives them. A value FastSign doesn't know is left out.
    private func applyPreloadedSetup(_ patch: PreloadedSetup.Patch) -> (applied: [String], ignored: [String]) {
        var new = prefs
        var applied: [String] = [], ignored: [String] = []
        func take<Value: RawRepresentable<String>>(_ name: String, _ raw: String?, _ setting: WritableKeyPath<Preferences, Value>) {
            guard let raw else { return }
            guard let value = Value(rawValue: raw) else { return ignored.append(name) }
            new[keyPath: setting] = value
            applied.append("\(name)=\(raw)")
        }
        take("startPage", patch.startPage, \.startPage)
        // Discover is on screen by now, and reads its side from here.
        if !applied.isEmpty { UserDefaults.standard.set(new.startPage.rawValue, forKey: DiscoverSide.storageKey) }
        take("appearance", patch.appearance, \.appearance)
        take("installScreen", patch.installStyle, \.installStyle)
        take("iconStyle", patch.heroStyle, \.heroStyle)
        take("accent", patch.accent, \.accent)
        if !applied.isEmpty { updatePrefs { $0 = new } }
        return (applied, ignored)
    }

    /// Pre-loaded repos still to add, saved so one that couldn't be reached is tried on the next launches.
    private struct PendingRepo: Codable { var link: String; var triesLeft: Int }
    static let pendingReposKey = "sources.bundledPending"

    private func addBundledRepos(_ new: [URL]) async {
        let defaults = UserDefaults.standard
        var pending = defaults.data(forKey: Self.pendingReposKey)
            .flatMap { try? JSONDecoder().decode([PendingRepo].self, from: $0) } ?? []
        for url in new where !pending.contains(where: { $0.link == url.absoluteString }) {
            pending.append(PendingRepo(link: url.absoluteString, triesLeft: 5))
        }
        var still: [PendingRepo] = []
        for var repo in pending {
            switch await catalogue.checkSource(repo.link) {
            case .success(let candidate):
                catalogue.addSources([candidate])
                FSLog.engine.notice("pre-loaded repo added: \(candidate.parsed.appCount) apps")
            case .failure(let problem):
                let retry: Bool
                switch problem {
                case .offline, .unreachable, .timedOut: retry = true
                case .status(let code): retry = code >= 500
                default: retry = false   // already added, not a repo, no apps: nothing to try again
                }
                repo.triesLeft -= 1
                if retry && repo.triesLeft > 0 { still.append(repo) }
                FSLog.engine.notice("pre-loaded repo not added: \(String(describing: problem), privacy: .public)")
            }
        }
        if still.isEmpty { defaults.removeObject(forKey: Self.pendingReposKey) }
        else if let data = try? JSONEncoder().encode(still) { defaults.set(data, forKey: Self.pendingReposKey) }
    }
}
