import Foundation

/// An IPA opened from a file, as the app page shows it. The page, Get and Customise all work on catalogue builds,
/// so the copied file stands in as a one-build group whose download is the file itself.
struct ImportedApp: Hashable {
    let local: URL
    let inspection: AppInspection
    /// Worked out once: AppGroup's init does real work and the page reads it on every render.
    let group: AppGroup

    init(local: URL, inspection: AppInspection) {
        self.local = local
        self.inspection = inspection
        let build = CatalogueBuild(rawName: inspection.name, bundleID: inspection.bundleID, developer: "",
                                   version: inspection.version, date: "", size: inspection.sizeBytes,
                                   minOS: inspection.minimumOS.isEmpty ? nil : inspection.minimumOS, iconURL: nil,
                                   downloadURL: local, sourceName: "Imported", sourceURL: nil, appURL: nil,
                                   pickNote: nil, feedID: nil, displayName: inspection.name, facts: nil)
        group = AppGroup(id: inspection.bundleID.lowercased(), name: inspection.name, builds: [build])
    }

    var build: CatalogueBuild { group.builds[0] }
}

enum ImportState: Hashable {
    case reading
    case ready(ImportedApp)
    case failed
}

extension AppRoute {
    /// A Library record's page: an imported app opens from its kept IPA, so it never lands on "Not in your
    /// sources". An update named by `buildID` comes from a source, so that one stays a catalogue page.
    @MainActor init(record app: InstalledApp, in catalogue: CatalogueStore, buildID: String? = nil) {
        let kept = buildID == nil && ImportedIPA.file(app.importedIPA) != nil ? app.importedIPA : nil
        let key = catalogue.group(for: app)?.id ?? (app.canonicalBundleID ?? app.originalBundleID).lowercased()
        self.init(groupKey: key, buildID: buildID, local: kept)
    }
}

extension AppModel {
    func importedApp(_ key: String?) -> ImportedApp? {
        guard let key, case .ready(let app) = imports[key] else { return nil }
        return app
    }

    /// On top of whichever tab is showing, so an import never pulls the user somewhere else.
    func push(_ route: AppRoute) {
        switch tab {
        case .browse: browsePath.append(route)
        case .library: libraryPath.append(route)
        case .search: pendingSearchRoute = route
        case .category(let slug): categoryPaths[slug, default: []].append(route)
        }
    }

    /// Has an imported app signed while its page is open, so Get only has to hand it over. `draft`: the choices in
    /// the editor, once there's a pause in changing them.
    func signAhead(_ build: CatalogueBuild, draft: SignOptions?) async {
        guard build.downloadURL.isFileURL, !isBusy else { return }
        if draft != nil {
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled || isBusy { return }
        }
        let options = importedRequest(build, options: draft).options
        await engine.signAhead(build.downloadURL, options: options, certificateID: certificate(for: options)?.id)
    }

    /// Get from an imported app's page: the kept file, signed in place, with the icon read from inside it.
    func importedRequest(_ build: CatalogueBuild, options: SignOptions?) -> InstallRequest {
        let options = options ?? rememberedOptions(for: build.bundleID)
        let icon = imports.values.lazy.compactMap { state -> Data? in
            guard case .ready(let app) = state, app.local == build.downloadURL else { return nil }
            return app.inspection.iconPNG
        }.first
        return InstallRequest(source: .local(build.downloadURL), title: options.displayName ?? build.rawName,
                              subtitle: nil, bundleID: build.bundleID, version: build.version,
                              sizeBytes: build.size, iconURL: nil, iconPNG: icon, sourceName: nil,
                              downloadURL: nil, options: options)
    }
}
