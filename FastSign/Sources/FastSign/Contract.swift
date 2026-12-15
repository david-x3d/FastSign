// Contract between the UI (Views/) and the engine (Engine/). Owned by the lead; change only by agreement.
// The engine implements `SigningEngine`; the UI only talks to it through this file's types.

import Foundation

/// An imported signing identity (.p12 + .mobileprovision).
public struct Certificate: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case development, adHoc, enterprise, appStore, unknown }
    public var id: String                // sha256 of the leaf cert, hex
    public var name: String              // leaf CN, e.g. "iPhone Distribution: Amber Genry (V2T5CJNXU7)"
    public var teamID: String
    public var teamName: String
    public var kind: Kind
    public var applicationIdentifier: String   // profile's, e.g. "TEAM.*" or "TEAM.app.x.y"
    public var expires: Date             // earlier of cert notAfter and profile ExpirationDate
    public var deviceCount: Int
    public var includesThisDevice: Bool?  // nil = unknown
    public var grantedEntitlements: [String] // keys the profile grants
    public var appGroups: [String]
    public var revoked: Bool?            // nil = not checked yet
    public var checkedAt: Date?
}

/// What we learned from an IPA before signing.
public struct AppInspection: Codable, Hashable, Sendable {
    public var name: String
    public var bundleID: String
    public var version: String           // CFBundleShortVersionString
    public var build: String             // CFBundleVersion
    public var minimumOS: String
    public var sizeBytes: Int64          // unpacked
    public var encrypted: Bool
    public var injectedLibraries: [String]   // dylib / framework names added by tweaks
    public var extensions: [String]          // appex names
    public var iconPNG: Data?
}

/// One plain-language check shown before installing.
public struct PreflightCheck: Codable, Hashable, Identifiable, Sendable {
    public enum Level: String, Codable, Sendable { case ok, info, warning, blocker }
    public var id: String                // stable key, e.g. "cert.expiry", "app.encrypted"
    public var label: String             // "Certificate"
    public var value: String             // "84 days" (machine-ish value, shown in Plex Mono)
    public var level: Level
    public var detail: String?           // one sentence when level != ok
}

/// Options the user can choose per app (remembered by original bundle ID).
public struct SignOptions: Codable, Hashable, Sendable {
    public var bundleID: String?         // nil = keep original
    public var displayName: String?      // nil = keep original
    public var secondCopy: Bool = false  // install alongside an existing copy (changes bundle ID)
    public var removeExtensions: [String] = []
    /// Lower-case hex SHA-256 the downloaded IPA must match (from the app feed), checked before signing.
    /// nil = not known. Set per Get, never remembered.
    public var expectedSHA256: String? = nil
    public init() {}
}

/// Where an IPA comes from.
public enum AppSource: Hashable, Sendable {
    case remote(URL)                     // catalogue download (https)
    case local(URL)                      // a file already in our container (after import)
}

/// Live progress of one Get. The UI renders this; the engine publishes it.
public enum InstallStage: Equatable, Sendable {
    case queued
    case downloading(received: Int64, total: Int64?)
    case preparing                       // unzip + inspect
    case signing(fraction: Double?)
    case verifying
    case waitingForApproval              // Apple's "would like to install" alert is up
    case installing(fraction: Double?)   // iOS is pulling the IPA / installing
    case done(seconds: Double)
    case failed(InstallFailure)
}

public struct InstallFailure: Error, Equatable, Sendable {
    public var title: String             // "Install didn't start"
    public var reason: String            // one plain sentence
    public var action: String?           // "Try Again", "Delete the old copy", ...
    public var log: String               // copyable detail
    /// The user cancelled on purpose (our Cancel or Apple's prompt): the app closes quietly, no error shown.
    public var isCancellation = false
}

/// The engine. All methods are safe to call from the main actor.
@MainActor
public protocol SigningEngine: AnyObject {
    var certificates: [Certificate] { get }
    var activeCertificate: Certificate? { get }

    /// Import from a .zip (containing .p12 + .mobileprovision), or the two files. Password may be nil
    /// (tries empty first). Throws CertificateImportError.needsPassword when one is required.
    func importCertificate(files: [URL], password: String?) async throws -> Certificate
    func setActive(_ certificate: Certificate)
    func remove(_ certificate: Certificate)
    func checkRevocation(_ certificate: Certificate) async -> Certificate

    /// Copies a user-provided IPA (security-scoped URL) into our container and inspects it.
    func importIPA(_ url: URL) async throws -> (local: URL, inspection: AppInspection)
    func inspect(_ localIPA: URL) async throws -> AppInspection

    /// Plain checks for this app with the active certificate.
    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String) async -> [PreflightCheck]

    /// Download if needed, sign on device, serve on 127.0.0.1, open the itms-services URL, watch to the end.
    /// Returns a stream of stages; the last element is .done or .failed.
    func install(_ source: AppSource, title: String, options: SignOptions) -> AsyncStream<InstallStage>
    func cancel()
    /// Open Apple's install prompt again (it was dismissed or never noticed). No-op once iOS is fetching the app.
    func reopenPrompt()

    /// Is this bundle ID installed (best effort, private API with fallbacks)?
    func isInstalled(bundleID: String) -> Bool
    func open(bundleID: String) -> Bool
}

public enum CertificateImportError: Error, Equatable, Sendable {
    case needsPassword
    case wrongPassword
    case missingFiles(String)
    case invalid(String)
}

/// The only server FastSign talks to for installs: a stateless manifest echo on fastsign.dev.
/// It only accepts IPA URLs on http://127.0.0.1, so it can't be used to install anything remote.
public enum ManifestEndpoint {
    public static let base = URL(string: "https://fastsign.dev/local/manifest.plist")!
    /// itms-services URL for an IPA served by our local server.
    public static func itmsURL(ipa: URL, bundleID: String, version: String, title: String, nonce: String) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "u", value: ipa.absoluteString),
            .init(name: "b", value: bundleID),
            .init(name: "v", value: version),
            .init(name: "t", value: title),
            .init(name: "n", value: nonce),
        ]
        // URLComponents leaves "+" alone, which the Worker would read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        // The manifest URL itself must be percent-encoded inside the itms-services query.
        let manifest = c.url!.absoluteString
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed)!
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")!
    }
}

public extension SigningEngine {
    func reopenPrompt() {}
}
