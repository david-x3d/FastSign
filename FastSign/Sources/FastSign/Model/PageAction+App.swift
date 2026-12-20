import Foundation

extension AppModel {
    /// The page's action for the build shown, using the installed record's build identity.
    func pageAction(for build: CatalogueBuild, choice: CertificateIDChoice? = nil) -> PageAction {
        if let current = session(for: build.bundleID), current.isRunning { return .progress }
        if isBusy { return .blocked }
        let app: InstalledApp
        if let choice {
            guard let target = certificateRecord(choice.id), isInstalled(record: target),
                  (target.options?.certificateApp ?? target.originalBundleID).lowercased() == choice.app
            else { return .get }
            app = target
        } else {
            guard let original = record(for: build.bundleID), isInstalled(build.bundleID) else { return .get }
            app = original
        }
        let selected = PageBuildIdentity(variant: catalogue.variant(of: build),
                                         downloadURL: build.downloadURL, feedID: build.feedID)
        let installed = installedIdentity(for: app, in: catalogue.group(for: build.bundleID))
        return PageAction.resolve(versionOrder: VersionOrder.compare(build.version, app.version),
                                  selected: selected, installed: installed,
                                  needsReapply: needsReapply(build.bundleID))
    }

    func perform(_ action: PageAction, build: CatalogueBuild) {
        switch action {
        case .get, .update, .reinstall: get(build)
        case .open: open(build.bundleID)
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
