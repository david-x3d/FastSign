#if DEBUG
import Foundation

extension AppModel {
    /// `-FSLens <name>`: routes to the lens that owns the name. Release builds have no lenses.
    func openLens(_ name: String) async {
        if name.hasPrefix("bg-") { return await openBackgroundLens(name) }
        if name.hasPrefix("library-") { return await openLibraryLens(name) }
        if name.hasPrefix("cert-") { return await openCertificateLens(name) }
        if name.hasPrefix("customise") { return await openCustomiseLens(name) }
        if name.hasPrefix("sources-") { return await openSourcesLens(name) }
        if name.hasPrefix("install-fail-") || name == "install-warn-team" || name == "install-queued" || name == "background-progress" {
            return await openInstallDiagnosisLens(name)
        }
        if name.hasPrefix("search-") { return await openSearchLens(name) }
        if name.hasPrefix("import-") { return await openImportLens(name) }
        if name.hasPrefix("install-") { return await openInstallLens(name) }
    }
}
#endif
