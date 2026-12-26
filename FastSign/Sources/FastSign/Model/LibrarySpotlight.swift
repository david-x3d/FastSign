import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

/// Puts your Library in Spotlight, so searching for an app also finds it in FastSign. Never leaves the phone.
enum LibrarySpotlight {
    static let domain = "dev.fastsign.library"

    static func index(_ apps: [InstalledApp]) {
        // Just replace all of it. There are only ever a few dozen.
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
    /// They tapped one in Spotlight, so open its page. If no source has it, open the list.
    func openFromSpotlight(_ activity: NSUserActivity) {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let app = library.first(where: { $0.installedBundleID == id }) else { return }
        tab = .library
        libraryPath = NavigationPath()
        let route = AppRoute(record: app, in: catalogue)
        if route.local != nil || catalogue.group(for: app) != nil {
            libraryPath.append(route)
        } else {
            libraryPath.append(LibraryRoute.manage)
        }
    }
}
