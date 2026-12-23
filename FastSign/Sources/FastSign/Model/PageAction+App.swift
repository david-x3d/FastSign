import Foundation

extension AppModel {
    /// The page's action for the build shown, using the installed record's build identity.
    func pageAction(for build: CatalogueBuild, choice: CertificateIDChoice? = nil) -> PageAction {
        if let current = session(for: build.bundleID), current.isRunning { return .progress }
        if isBusy { return .blocked }
        let app: InstalledApp
        let reapply: Bool
        if let choice {
            guard let target = certificateRecord(choice.id), isInstalled(record: target),
                  recordMatchesApp(target, app: choice.app)
            else { return .get }
            app = target
            reapply = needsReapply(target, choice: choice, build: build)
        } else {
            guard let original = record(for: build), isInstalled(record: original) else { return .get }
            app = original
            reapply = needsReapply(build.bundleID)
        }
        let selected = PageBuildIdentity(variant: catalogue.variant(of: build),
                                         downloadURL: build.downloadURL, feedID: build.feedID)
        let group = catalogue.group(for: build.groupKey)
        let installed = installedIdentity(for: app, in: group)
        return PageAction.resolve(versionOrder: VersionOrder.compare(build.version, app.version),
                                  selected: selected, installed: installed,
                                  needsReapply: reapply,
                                  isSomethingElse: group?.isSomethingElse(build, than: app.version, variant: app.variant, tweak: app.tweak) == true)
    }

    /// The Library's record of the app this build installs. An ID that may be another app's only counts when the record
    /// is of the app the build is filed under.
    func record(for build: CatalogueBuild) -> InstalledApp? {
        guard let app = record(for: build.bundleID) else { return nil }
        if build.bundleIDInDoubt {
            // The catalogue may still be loading, so a missing group counts as its own key.
            let installed = app.group { catalogue.group(for: $0) }?.id ?? app.originalBundleID.lowercased()
            guard installed == catalogue.group(for: build.groupKey)?.id ?? build.groupKey else { return nil }
        }
        return app
    }

    /// Whether the active certificate-ID copy was signed with different choices than the ones remembered now.
    /// Certificate-ID installs force bundle ID, certificate app and notifications, so ignore those overrides.
    private func needsReapply(_ app: InstalledApp, choice: CertificateIDChoice, build: CatalogueBuild) -> Bool {
        var signed = app.options ?? SignOptions()
        var remembered = customisation(for: build.bundleID)
        signed.expectedSHA256 = nil
        signed.replacingCertificateApp = false
        signed.certificateApp = nil
        if let id = signed.bundleID, id.caseInsensitiveCompare(choice.id) == .orderedSame {
            signed.bundleID = nil
        }
        signed.notifications = false
        remembered.expectedSHA256 = nil
        remembered.replacingCertificateApp = false
        remembered.certificateApp = nil
        remembered.bundleID = nil
        remembered.notifications = false
        return differs(remembered, from: signed, on: app)
    }

    /// `choice`: the certificate ID the action was worked out for (installedChoice), if any.
    func perform(_ action: PageAction, build: CatalogueBuild, choice: CertificateIDChoice? = nil) {
        switch action {
        case .get, .update, .reinstall: get(build, using: choice)
        case .open:
            if let choice, let app = certificateRecord(choice.id) { open(app) } else { open(build.bundleID) }
        case .progress, .blocked: showInstallSheet = session != nil
        }
    }

    /// The installed build as the catalogue knows it, when the record's link still matches one of the group's
    /// builds. That recovers a tweak variant an old record did not save and the stable feed id; otherwise the
    /// record's own fields are used, and a missing variant stays uncertain.
    private func installedIdentity(for app: InstalledApp, in group: AppGroup?) -> PageBuildIdentity {
        if let group, let url = app.downloadURL {
            let location = PageBuildIdentity.location(of: url)
            if let match = group.builds.first(where: {
                $0.version == app.version && PageBuildIdentity.location(of: $0.downloadURL) == location
            }) {
                return PageBuildIdentity(variant: catalogue.variant(of: match),
                                         downloadURL: match.downloadURL, feedID: match.feedID)
            }
        }
        let known = app.variant != nil || (app.importedIPA == nil && app.downloadURL != nil)
        return PageBuildIdentity(variant: app.variant, variantKnown: known, downloadURL: app.downloadURL)
    }
}
