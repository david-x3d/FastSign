import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

/// The Library in Spotlight: each app FastSign installed, by name, build line, version and bundle ID, so
/// "wq files" in Spotlight offers "WQ Files, in FastSign" next to the app itself. On this device only; Spotlight
/// never sends it anywhere. Tapping it opens the app's page in Library (AppModel.openFromSpotlight).
enum LibrarySpotlight {
    static let domain = "dev.fastsign.library"

    static func index(_ apps: [InstalledApp]) {
        // Replace the lot: removed apps go, renamed ones update. A library is tens of rows, so this is cheap.
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            let items = apps.map(item)
            guard !items.isEmpty else { return }
            CSSearchableIndex.default().indexSearchableItems(items)
        }
    }

    private static func item(_ app: InstalledApp) -> CSSearchableItem {
        let a = CSSearchableItemAttributeSet(contentType: .content)
        a.title = app.name
        let build = [app.variant, app.version].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        a.contentDescription = build.isEmpty ? "In FastSign" : "\(build), in FastSign"
        a.keywords = [app.originalBundleID, app.variant].compactMap { $0 }
        a.thumbnailData = app.iconPNG
        return CSSearchableItem(uniqueIdentifier: app.installedBundleID, domainIdentifier: domain, attributeSet: a)
    }
}

extension AppModel {
    /// A Spotlight result tapped: the app's page from Library, or the manage list for an app no source carries.
    func openFromSpotlight(_ activity: NSUserActivity) {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let app = library.first(where: { $0.installedBundleID == id }) else { return }
        tab = .library
        libraryPath = NavigationPath()
        if catalogue.group(for: app.originalBundleID) != nil {
            libraryPath.append(AppRoute(groupKey: app.originalBundleID.lowercased()))
        } else {
            libraryPath.append(LibraryRoute.manage)
        }
    }
}
