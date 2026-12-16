import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

/// The Library in Spotlight: each app FastSign installed, by name, build line, version and bundle ID, so searching
/// an app's name offers it "in FastSign" next to the app itself. On this device only; Spotlight never sends it
/// anywhere. Tapping it opens the app's page in Library (AppModel.openFromSpotlight).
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
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = app.name
        let build = [app.variant, app.version].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        attributes.contentDescription = build.isEmpty ? "In FastSign" : "\(build), in FastSign"
        attributes.keywords = [app.originalBundleID, app.variant].compactMap { $0 }
        attributes.thumbnailData = app.iconPNG
        return CSSearchableItem(uniqueIdentifier: app.installedBundleID, domainIdentifier: domain,
                                attributeSet: attributes)
    }
}

extension AppModel {
    /// A Spotlight result tapped: the app's page from Library (an import's from its kept file), or the manage list for
    /// an app no source carries.
    func openFromSpotlight(_ activity: NSUserActivity) {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let app = library.first(where: { $0.installedBundleID == id }) else { return }
        tab = .library
        libraryPath = NavigationPath()
        let route = AppRoute(record: app)
        if route.local != nil || catalogue.group(for: app.originalBundleID) != nil {
            libraryPath.append(route)
        } else {
            libraryPath.append(LibraryRoute.manage)
        }
    }
}
