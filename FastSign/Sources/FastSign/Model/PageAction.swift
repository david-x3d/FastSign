import Foundation

/// What the main action means for the build currently shown. Build identity tells Open (the installed copy) from
/// Reinstall (a different build of the same version). No progress figure in here on purpose: rows re-render when the
/// state changes, and only the live ring follows each tick.
enum PageAction: Equatable, Sendable {
    case get, update, open, reinstall, progress, blocked

    /// The button label. Progress and the blocked state draw their own copy.
    var title: String? {
        switch self {
        case .get: "Get"
        case .update: "Update"
        case .open: "Open"
        case .reinstall: "Reinstall"
        case .progress, .blocked: nil
        }
    }

    var symbol: String? {
        switch self {
        case .get: "icloud.and.arrow.down"
        case .update, .reinstall: "arrow.clockwise"
        case .open, .progress, .blocked: nil
        }
    }

    /// The action starts a Get for the shown build; Open only launches what is already installed.
    var startsInstall: Bool {
        switch self {
        case .get, .update, .reinstall: true
        case .open, .progress, .blocked: false
        }
    }

    var opensInstalled: Bool { self == .open }

    /// Resolves the action from the shown build and the installed record.
    ///
    /// - `versionOrder`: VersionOrder.compare(selected.version, installed.version): positive when selected is newer.
    /// - `needsReapply`: the installed copy was signed with different customisation than is remembered now.
    /// - `isSomethingElse`: the shown build isn't another version of the installed copy (AppGroup.isSomethingElse).
    ///
    /// A build that is something else is a Get, as if the app weren't there. Otherwise a newer build is always Update.
    /// An older build keeps the existing Open fallback. For the same version, only a positively different build becomes Reinstall; an identity we cannot establish stays Open.
    static func resolve(versionOrder: Int, selected: PageBuildIdentity, installed: PageBuildIdentity,
                        needsReapply: Bool, isSomethingElse: Bool = false) -> PageAction {
        if isSomethingElse { return .get }
        if versionOrder > 0 { return .update }
        if versionOrder == 0, PageBuildIdentity.match(selected, installed) == .different { return .reinstall }
        return needsReapply ? .reinstall : .open
    }
}

/// The parts of a build that can be compared with an install record. Identity is judged from stable evidence only:
/// a feed id, the file location (ignoring FastSign's rotating hosted-link token and any query), or the cleaned
/// variant. Anything missing is uncertain and must not turn Open into Reinstall.
struct PageBuildIdentity: Equatable, Sendable {
    var variant: String?
    /// True when `variant == nil` is known to mean the plain app, not an old record that never saved a variant.
    var variantKnown: Bool
    var location: String?
    var feedID: String?

    init(variant: String?, variantKnown: Bool = true, downloadURL: URL?, feedID: String? = nil) {
        self.variant = variant
        self.variantKnown = variantKnown
        self.location = downloadURL.map(Self.location(of:))
        self.feedID = feedID.flatMap { $0.isEmpty ? nil : $0 }
    }

    enum Match: Equatable, Sendable { case same, different, uncertain }

    static func match(_ a: PageBuildIdentity, _ b: PageBuildIdentity) -> Match {
        if let fa = a.feedID, let fb = b.feedID {
            if fa == fb { return .same }
        }
        if let la = a.location, let lb = b.location {
            if la == lb { return .same }
            return .different
        }
        if let fa = a.feedID, let fb = b.feedID, fa != fb { return .different }
        if a.variantKnown, b.variantKnown {
            return normalisedVariant(a.variant) == normalisedVariant(b.variant) ? .same : .different
        }
        return .uncertain
    }

    /// Host and path enough to recognise the same file. FastSign's hosted base carries a daily token
    /// (/d/<token>/uploads/...), so the token is dropped; query strings are ignored for the same reason.
    static func location(of url: URL) -> String {
        if url.isFileURL { return "file:" + url.standardizedFileURL.path }
        let host = (url.host() ?? "").lowercased()
        var parts = url.pathComponents.filter { $0 != "/" }
        if host == "fastsign.dev" || host.hasSuffix(".fastsign.dev") {
            if parts.count >= 4, parts[0] == "d", parts[2] == "uploads" { parts.remove(at: 1) }
        }
        return host + "/" + parts.joined(separator: "/")
    }

    static func normalisedVariant(_ text: String?) -> String? {
        guard let text else { return nil }
        let folded = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        return folded.isEmpty ? nil : folded
    }
}
