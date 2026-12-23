import Foundation

/// The certificate that signed an installed app, as far as FastSign can tell.
/// Every app stops opening when its own signer ends or is revoked, whichever certificate is active now.
struct AppSigner: Hashable {
    /// The certificate's id, or "unknown" when nothing fits (a legacy record whose team matches no certificate).
    var key: String
    /// The live certificate when FastSign still has it (revocation is only known then).
    var certificate: Certificate?
    var holder: String?
    var expires: Date?

    init(_ certificate: Certificate) {
        key = certificate.id
        self.certificate = certificate
        holder = Pass.holder(certificate)
        expires = certificate.expires
    }

    init(key: String, holder: String?, expires: Date?) {
        self.key = key
        certificate = nil
        self.holder = holder
        self.expires = expires
    }

    static let unknown = AppSigner(key: "unknown", holder: nil, expires: nil)

    enum State: Equatable {
        case fine
        /// Ends within PassStatus.endingDays.
        case ending(Date)
        case ended(Date)
        /// When FastSign learned of it (the certificate's last check), if known.
        case revoked(Date?)

        var isDead: Bool {
            switch self { case .ended, .revoked: true; default: false }
        }
    }

    func state(now: Date = .now) -> State {
        if let certificate, certificate.revoked == true { return .revoked(certificate.checkedAt) }
        guard let expires else { return .fine }
        if expires <= now { return .ended(expires) }
        if Fmt.days(until: expires, from: now) < PassStatus.endingDays { return .ending(expires) }
        return .fine
    }
}

/// Library's apps sorted into what needs you and the calm grid, grouped by the day they stop opening.
struct LibraryTriage {
    struct Need: Identifiable {
        enum Kind: Int, Comparable {
            case updateKeepsData, updateClearsData, revoked, ended, ending
            static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }
        enum Action: Equatable {
            case update(CatalogueBuild, keepsData: Bool)
            case reinstall
        }
        var app: InstalledApp
        var kind: Kind
        var reason: String
        var action: Action?
        var signer: AppSigner
        var id: String { app.id }
        var isUpdateKeepingData: Bool {
            if case .update(_, true) = action { return true }
            return false
        }
        /// The action replaces a copy from another team (or one whose team is unknown): iOS won't install over it,
        /// so it has to be deleted first, data and all. Such an action is never the lime one.
        var clearsData: Bool {
            switch action {
            case .update(_, let keeps): !keeps
            case .reinstall: !keepsData
            case nil: false
            }
        }
        /// Same team and App ID as the active certificate (AppModel.updateKeepsData).
        var keepsData = true
    }

    struct Group: Identifiable {
        var signer: AppSigner
        var apps: [InstalledApp]
        var id: String { signer.key }
    }

    var needs: [Need] = []
    var groups: [Group] = []
    /// Records whose app isn't on this device any more (deleted from the Home Screen): counted apart, never "working".
    var gone: [InstalledApp] = []
    /// Apps per signing certificate id, every app (Needs you included), for the fan's "Ad hoc, 5 apps".
    var counts: [String: Int] = [:]
    /// Lower-cased display names held by more than one app: those tiles add their version as a second line.
    var sharedNames: Set<String> = []
    /// Headers only when they tell you something: more than one group, or one not signed by the active pass.
    var showsGroupHeaders = false

    var isEmpty: Bool { needs.isEmpty && groups.isEmpty && gone.isEmpty }
}

extension AppModel {
    /// Who signed `app`: its saved certificate (live if FastSign still has it, else the cached holder and end),
    /// else, for records from before certificateID, the best certificate of its team. Among several of one team,
    /// the fit is one that was still valid at install, preferring a usable one (no false "stopped opening" for an
    /// app that was really signed by the healthy one), the active one first, else the one ending soonest after
    /// the install. Nothing of its team: unknown.
    func signer(for app: InstalledApp) -> AppSigner {
        if let id = app.certificateID {
            if let certificate = certificates.first(where: { $0.id == id }) { return AppSigner(certificate) }
            if app.signerExpires != nil || app.signerName != nil {
                return AppSigner(key: id, holder: app.signerName, expires: app.signerExpires)
            }
        }
        guard let team = app.teamID else { return .unknown }
        let same = certificates.filter { $0.teamID == team }
        guard !same.isEmpty else { return .unknown }
        let valid = same.filter { $0.expires > app.installedAt }
        let pool = valid.isEmpty ? same : valid
        let usable = pool.filter(CertificateFan.usable)
        if let active = activeCertificate, usable.contains(where: { $0.id == active.id }) { return AppSigner(active) }
        let pick = (usable.isEmpty ? pool : usable).min { $0.expires < $1.expires }!
        return AppSigner(pick)
    }

    /// Apps per signing certificate id (the fan's "Ad hoc, 5 apps").
    var appCounts: [String: Int] {
        library.reduce(into: [:]) { counts, app in counts[signer(for: app).key, default: 0] += 1 }
    }

    /// The active certificate can sign right now.
    var activeCanSign: Bool {
        activeCertificate.map(CertificateFan.usable) ?? false
    }

    /// The whole Library, triaged. Needs you, in order: updates that keep data, updates that don't,
    /// revoked, ended, then ending within two weeks; those apps leave the grid. The rest group by signer,
    /// soonest end first; two certificates ending the same day stay separate.
    func libraryTriage(now: Date = .now) -> LibraryTriage {
        var triage = LibraryTriage()
        let active = activeCertificate
        var names: [String: Int] = [:]
        var byKey: [String: LibraryTriage.Group] = [:]
        let ledger = InstallLedger.all()
        // Newest install first inside a group.
        for app in library.sorted(by: { $0.installedAt > $1.installedAt }) {
            if !isInstalled(record: app) { triage.gone.append(app); continue }
            let signer = self.signer(for: app)
            triage.counts[signer.key, default: 0] += 1
            names[app.name.lowercased(), default: 0] += 1
            let state = signer.state(now: now)
            let signing = certificate(for: app)
            let canSign = canSign(app)
            let newer = canSign ? self.update(for: app) : nil
            let keeps = updateKeepsData(app, ledger: ledger)
            let need: LibraryTriage.Need? = {
                switch state {
                case .revoked(let on):
                    let when = on.map { " on " + Pass.shortDate($0) } ?? ""
                    let action = deadAction(app, update: newer, keeps: keeps, signer: signer)
                    return .init(app: app, kind: .revoked,
                                 reason: Self.withTeamNote("Stopped opening\(when). Its certificate was revoked", action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                case .ended(let on):
                    let action = deadAction(app, update: newer, keeps: keeps, signer: signer)
                    return .init(app: app, kind: .ended,
                                 reason: Self.withTeamNote("Stopped opening on \(Pass.shortDate(on)). Its certificate ended", action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                default: break
                }
                if let newer {
                    let ready = newer.isUnchecked
                        ? "Update in \(newer.sourceName). FastSign can't see if it's the same tweak" : "Update ready"
                    return .init(app: app, kind: keeps ? .updateKeepsData : .updateClearsData,
                                 reason: keeps ? ready + (newer.isUnchecked ? "" : ", keeps your data")
                                               : ready + ". Delete it first; that clears its data",
                                 action: .update(newer, keepsData: keeps), signer: signer, keepsData: keeps)
                }
                if case .ending(let end) = state {
                    // Reinstall only helps when the certificate it would use outlasts the app's own.
                    let outlasts = canSign && signing.map { $0.id != signer.key && $0.expires > end } == true
                    let action: LibraryTriage.Need.Action? = outlasts && canReinstall(app) ? .reinstall : nil
                    return .init(app: app, kind: .ending, reason: Self.withTeamNote(Self.stopsOpening(end, now: now), action, keeps),
                                 action: action, signer: signer, keepsData: keeps)
                }
                return nil
            }()
            if let need {
                triage.needs.append(need)
            } else {
                byKey[signer.key, default: .init(signer: signer, apps: [])].apps.append(app)
            }
        }
        triage.needs.sort { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            let endA = a.signer.expires ?? .distantFuture, endB = b.signer.expires ?? .distantFuture
            return endA != endB ? endA < endB : a.app.installedAt > b.app.installedAt
        }
        triage.groups = byKey.values.sorted { a, b in
            let endA = a.signer.expires ?? .distantFuture, endB = b.signer.expires ?? .distantFuture
            if endA != endB { return endA < endB }
            return (a.signer.holder ?? "", a.signer.key) < (b.signer.holder ?? "", b.signer.key)
        }
        triage.sharedNames = Set(names.filter { $0.value > 1 }.keys)
        triage.showsGroupHeaders = triage.groups.count > 1
            || (triage.groups.first.map { $0.signer.key != active?.id } ?? false)
        return triage
    }

    /// A dead app: Update when there is one (it re-signs with the active certificate and brings the newer
    /// build), else Reinstall. Nothing when its certificate can't sign or is the one that died.
    private func deadAction(_ app: InstalledApp, update: CatalogueBuild?, keeps: Bool,
                            signer: AppSigner) -> LibraryTriage.Need.Action? {
        guard canSign(app), certificate(for: app)?.id != signer.key else { return nil }
        if let update { return .update(update, keepsData: keeps) }
        return canReinstall(app) ? .reinstall : nil
    }

    /// The other-team Update row's honesty for any action that replaces another team's copy: iOS refuses to
    /// install over it, so say it must be deleted first and that this clears its data.
    static func withTeamNote(_ reason: String, _ action: LibraryTriage.Need.Action?, _ keeps: Bool) -> String {
        guard action != nil, !keeps else { return reason }
        return reason + ". Delete it first; that clears its data"
    }

    /// "Stops opening today", "tomorrow", "in 6 days" (calendar days, so 11 pm tomorrow is still tomorrow).
    static func stopsOpening(_ end: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: end)).day ?? 0
        switch days {
        case ...0: return "Stops opening today"
        case 1: return "Stops opening tomorrow"
        default: return "Stops opening in \(days) days"
        }
    }

    // MARK: Reinstall

    /// A fresh Get of the same build, signed with the active certificate, into the same slot (its installed
    /// bundle ID, second copy and display name). The catalogue's matching build when it has one (so the feed's
    /// hash is checked), else the saved download link. nil for an app imported from a file.
    func reinstallRequest(for app: InstalledApp) -> InstallRequest? {
        // Its own remembered customisation: the original's under its ID, a copy's under the copy's.
        var options = choices(for: app)
        options.certificateApp = app.options?.certificateApp
        options.secondCopy = app.secondCopy
        let sameID = app.installedBundleID.caseInsensitiveCompare(app.originalBundleID) == .orderedSame
        options.bundleID = sameID ? nil : app.installedBundleID
        if let group = catalogue.group(for: app) {
            let sameVersion = group.builds.filter { $0.version == app.version }
            if let build = sameVersion.first(where: { catalogue.variant(of: $0) == app.variant }) ?? sameVersion.first {
                // Its own ID after all, so no copy to keep apart: its own name and settings.
                if app.mislisted, build.bundleID.caseInsensitiveCompare(app.installedBundleID) == .orderedSame {
                    return request(for: build)
                }
                let original = request(for: build, options: SignOptions()).title
                options.displayName = CopyNaming.reinstall(remembered: options.displayName, installed: app.name, original: original)
                return request(for: build, options: options)
            }
        }
        // Outside the catalogue only a copy is known to go by another name than the app's own.
        options.displayName = CopyNaming.reinstall(remembered: options.displayName, installed: app.name,
                                                   original: sameID && !app.secondCopy ? app.name : nil)
        let source: AppSource
        if let url = app.downloadURL {
            source = .remote(url)
        } else if let kept = ImportedIPA.file(app.importedIPA) {
            source = .local(kept)      // imported from Files, and the original IPA is still kept
        } else {
            return nil
        }
        return InstallRequest(source: source, title: options.displayName ?? app.name, subtitle: app.variant, bundleID: app.originalBundleID,
                              version: app.version, sizeBytes: app.sizeBytes, iconURL: app.iconURL, iconPNG: app.iconPNG,
                              sourceName: app.sourceName, downloadURL: app.downloadURL, options: options, app: app.canonicalBundleID)
    }

    /// Update from Library: the newer build into the same slot, so a copy updates the copy, not the original.
    func update(_ app: InstalledApp, to build: CatalogueBuild) {
        let ownID = app.mislisted && build.bundleID.caseInsensitiveCompare(app.installedBundleID) == .orderedSame
        guard app.secondCopy, !ownID else { return get(build) }
        var options = choices(for: app)
        options.bundleID = app.installedBundleID
        options.certificateApp = app.options?.certificateApp
        options.secondCopy = true
        options.notifications = false
        if options.displayName == nil { options.displayName = app.name }
        start(request(for: build, options: options))
    }

    func canReinstall(_ app: InstalledApp) -> Bool {
        app.downloadURL != nil || ImportedIPA.file(app.importedIPA) != nil
            || catalogue.group(for: app)?.builds.contains { $0.version == app.version } == true
    }

    func reinstall(_ app: InstalledApp) {
        guard let request = reinstallRequest(for: app) else { return }
        start(request)
    }

    /// The app's page in Discover (catalogue apps only).
    func showInBrowse(_ app: InstalledApp) {
        tab = .browse
        pendingAppBundleID = catalogue.group(for: app)?.id ?? app.originalBundleID
    }
}
