import Foundation

struct CertificateIDChoice: Equatable {
    let id: String
    let team: String
    let profile: String?
    let app: String
    let certificate: String
}

extension AppModel {
    func certificateChoice(for build: CatalogueBuild) -> CertificateIDChoice? {
        guard CertificateIDPolicy.suggested(app: build.groupKey, feedID: build.feedID, flag: build.facts?.suggestCertificateID),
              let cert = activeCertificate,
              let id = CertificateIDPolicy.target(cert.applicationIdentifier, team: cert.teamID),
              id.lowercased() != build.bundleID.lowercased() else { return nil }
        return CertificateIDChoice(id: id, team: cert.teamID, profile: cert.profileUUID,
                                   app: build.groupKey, certificate: cert.id)
    }

    func certificateRecord(_ id: String) -> InstalledApp? {
        library.first { $0.installedBundleID.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Whether a library record belongs to this canonical app, matching aliased listed bundle IDs and
    /// records saved before canonicalBundleID existed.
    func recordMatchesApp(_ record: InstalledApp, app: String) -> Bool {
        let wanted = catalogue.group(for: app)?.id.lowercased() ?? app.lowercased()
        let identities = [record.options?.certificateApp, record.canonicalBundleID, record.originalBundleID]
            .compactMap { $0 }
        return identities.contains { id in
            let lower = id.lowercased()
            return lower == wanted || (catalogue.group(for: id)?.id.lowercased() ?? lower) == wanted
        }
    }

    func certificateStatus(id: String, app: String, team: String) -> CertificateIDPolicy.Status {
        let record = certificateRecord(id)
        let copy = Workspace.copy(id)
        let same = record.map { recordMatchesApp($0, app: app) } ?? false
        return CertificateIDPolicy.status(id: id, ownID: Bundle.main.bundleIdentifier,
            installed: copy.installed, knownOwner: same,
            sameTeam: record?.teamID == team && (copy.teamID == nil || copy.teamID == team))
    }

    func get(_ build: CatalogueBuild, using choice: CertificateIDChoice?) {
        guard let choice else { return get(build) }
        guard choice == certificateChoice(for: build) else {
            certificateIDError = "The signing profile changed. Choose the certificate ID again."
            return
        }
        var options = customisation(for: build.bundleID)
        options.bundleID = choice.id
        options.certificateApp = choice.app
        options.notifications = false
        start(request(for: build, options: options))
    }
}
