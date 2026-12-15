import CryptoKit
import Foundation
import UIKit

/// The iPhone side of FastSign updating itself. The decisions are in SelfUpdate.swift (checked on Linux);
/// this file reads the running copy, the configured update source and the DEBUG launch arguments.
enum SelfUpdateLive {
    /// Next to the certificates, out of Documents (which Files can see).
    static let store = SelfUpdate.PendingStore(
        url: URL.applicationSupportDirectory.appending(path: "FastSign/self-update.json"))

    static var runningVersion: SelfUpdate.Version {
        SelfUpdate.Version(info: Bundle.main.infoDictionary ?? [:]) ?? .init(short: "0", build: "0")
    }

    /// The running FastSign's signed entitlements, read from its own executable once.
    nonisolated(unsafe) private static let signedEntitlements: [String: Any] = {
        guard let exe = Bundle.main.executableURL else { return [:] }
        return Entitlements.parse(ZS.inspectMachO(exe).entitlements)
    }()

    /// Who the new build has to be: the bundle ID iOS knows FastSign by, its team, application-identifier,
    /// keychain groups and App Groups as signed.
    static func target() -> SelfUpdate.Target {
        let ents = signedEntitlements
        let own = ProvisioningProfile.own
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var appID = ents["application-identifier"] as? String
        if appID == nil, let own { appID = own.isWildcard ? "\(own.teamID).\(bundleID)" : own.applicationIdentifier }
        var t = SelfUpdate.Target(
            bundleID: bundleID,
            running: runningVersion,
            teamID: ents["com.apple.developer.team-identifier"] as? String ?? own?.teamID,
            applicationIdentifier: appID,
            keychainGroups: ents["keychain-access-groups"] as? [String] ?? [],
            appGroups: ents["com.apple.security.application-groups"] as? [String] ?? [])
        #if DEBUG
        t.allowSameVersion = UserDefaults.standard.bool(forKey: "FSSelfUpdateAllowSame")
        #endif
        return t
    }

    /// SHA-256 of each certificate in FastSign's embedded profile: the same hex as Certificate.id.
    static var signerIDs: [String] {
        (ProvisioningProfile.own?.developerCertificates ?? []).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    /// The hand-off for this iOS, with DEBUG overrides (-FSSelfUpdateHandOff, -FSSelfUpdateSettle,
    /// -FSSelfUpdateExitDelay).
    @MainActor static func handOff() -> SelfUpdate.HandOff {
        let major = Int(UIDevice.current.systemVersion.split(separator: ".").first ?? "") ?? 0
        let base = SelfUpdate.HandOff.standard(iOSMajor: major)
        #if DEBUG
        let d = UserDefaults.standard
        func number(_ k: String) -> Double? { d.object(forKey: k) == nil ? nil : d.double(forKey: k) }
        return base.overridden(action: d.string(forKey: "FSSelfUpdateHandOff"), settle: number("FSSelfUpdateSettle"),
                               exitDelay: number("FSSelfUpdateExitDelay"))
        #else
        return base
        #endif
    }

    // MARK: Where updates come from

    /// Info.plist key for a release build's feed (https JSON, see SelfUpdate.parseFeed). Not set yet: hosting
    /// isn't decided. DEBUG builds also take `-FSSelfUpdate <link, feed, file URL or Documents/…>`.
    static let feedInfoKey = "FSSelfUpdateFeedURL"

    static var configuredSource: SelfUpdate.Source? {
        #if DEBUG
        if let arg = UserDefaults.standard.string(forKey: "FSSelfUpdate") {
            return SelfUpdate.source(fromArgument: arg, home: NSHomeDirectory())
        }
        #endif
        if let s = Bundle.main.object(forInfoDictionaryKey: feedInfoKey) as? String, let url = URL(string: s),
           url.scheme?.lowercased() == "https" {
            return .feed(url)
        }
        return nil
    }

    enum LookupError: Error { case unreachable, badFeed, missingFile, notAnApp }

    /// The build the source offers. A bare IPA link has no version until it's downloaded and signed.
    static func offer(from source: SelfUpdate.Source) async throws -> SelfUpdate.Offer {
        var sha: String?
        #if DEBUG
        sha = UserDefaults.standard.string(forKey: "FSSelfUpdateSHA256")?.lowercased()
        #endif
        switch source {
        case .ipa(let url):
            return .init(version: nil, location: .remote(url), sizeBytes: nil, sha256: sha)
        case .file(let url):
            guard FileManager.default.fileExists(atPath: url.path) else { throw LookupError.missingFile }
            let inspection = try? await Task.detached(priority: .userInitiated) { try AppInspector.inspect(ipa: url) }.value
            guard let inspection else { throw LookupError.notAnApp }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            return .init(version: .init(short: inspection.version, build: inspection.build), location: .file(url),
                         sizeBytes: size, sha256: sha)
        case .feed(let url):
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 10
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { throw LookupError.unreachable }
            var allowHTTP = false
            #if DEBUG
            allowHTTP = true
            #endif
            guard var o = SelfUpdate.parseFeed(data, feedURL: url, allowHTTP: allowHTTP) else { throw LookupError.badFeed }
            if o.sha256 == nil { o.sha256 = sha }
            return o
        }
    }

    /// FastSign's own icon for the install screen, from Info.plist's primary icon files.
    @MainActor static var iconPNG: Data? {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let files = (icons?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String] ?? []
        for name in files.reversed() + ["AppIcon60x60", "AppIcon"] {
            if let png = UIImage(named: name)?.pngData() { return png }
        }
        return nil
    }

    // MARK: Hand-off actions

    /// To the Home Screen, as if the user swiped up. The process carries on while the keep-alive runs.
    @MainActor static func suspendToHomeScreen() {
        UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
    }
}

/// What a self-update would sign with, and whether iOS should take it. Engines that can update FastSign conform
/// (LiveEngine); the UI asks through this, not the Contract.
struct SelfUpdateReadiness {
    var certificate: Certificate?
    var reason: SelfUpdate.PickReason?
    var problems: [SelfUpdate.Problem]
    var target: SelfUpdate.Target
}

@MainActor
protocol SelfUpdating: AnyObject {
    func selfUpdateReadiness() -> SelfUpdateReadiness
    /// Like `install`, signed with the readiness's certificate as the running FastSign, then handed off.
    func installSelf(_ source: AppSource, sha256: String?) -> AsyncStream<InstallStage>
}
