#if DEBUG
import Foundation

/// DEBUG lenses for Search (`-FSLens search-<state>`), with made-up recent searches held in memory only:
///   search-empty      before typing: Recent and Categories
///   search-typing     "yout": YouTube and its lines, YouTube Music and the rest, one row per app
///   search-typo       "spotfy": still finds Spotify
///   search-noresults  "zzqxv": the one plain line
/// iOS 26 puts the field in the tab bar; the lens sets its text but can't raise the keyboard.
extension AppModel {
    func openSearchLens(_ name: String) async {
        showOnboarding = false
        recentSearches.replace(with: ["youtube", "spotify eevee", "wq files", "cz.kolbi", "infuse"])
        tab = .search
        for _ in 0..<300 where !catalogue.groupsComplete { try? await Task.sleep(for: .milliseconds(100)) }
        switch name {
        case "search-typing": searchQuery = "yout"
        case "search-typo": searchQuery = "spotfy"
        case "search-noresults": searchQuery = "zzqxv"
        default: searchQuery = ""
        }
    }
}
#endif
