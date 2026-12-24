// Contract between the UI (Views/) and the engine (Engine/).
// The engine implements `SigningEngine`; the UI only talks to it through this file's types.

import Foundation

/// An imported signing identity (.p12 + .mobileprovision).
public struct Certificate: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case development, adHoc, enterprise, appStore, unknown }
    /// SHA-256 of the leaf certificate, hex. A second profile for the same leaf adds "." and a UUID (`leafID`).
    public var id: String
    public var name: String              // leaf CN, e.g. "iPhone Distribution: Jane Appleseed (A1B2C3D4E5)"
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
    public var profileName: String? = nil
    public var profileUUID: String? = nil    // replacing the profile keeps the certificate's id

    /// SHA-256 of the leaf certificate, the same for every profile stored with it.
    public var leafID: String { Self.leafID(id) }
    public static func leafID(_ id: String) -> String { String(id.prefix { $0 != "." }) }
}

/// What we learned from an IPA before signing.
public struct AppInspection: Codable, Hashable, Sendable {
    public var name: String
    public var bundleID: String
    public var version: String           // CFBundleShortVersionString
    public var build: String             // CFBundleVersion
    public var minimumOS: String         // the Info.plist's, which is what iOS checks at install
    public var sizeBytes: Int64          // unpacked
    public var encrypted: Bool
    public var injectedLibraries: [String]   // dylib / framework names added by tweaks
    public var extensions: [String]          // appex names
    public var iconPNG: Data?
    /// Mach-O files still App Store encrypted, relative to the .app. nil when unknown (feed or preview data).
    public var encryptedParts: [String]? = nil
    /// UIDeviceFamily (1 iPhone, 2 iPad) and the UIRequiredDeviceCapabilities the app requires. nil when unknown.
    public var deviceFamily: [Int]? = nil
    public var requiredCapabilities: [String]? = nil
    /// The main executable has a 64-bit ARM slice. nil when unknown.
    public var arm64: Bool? = nil
    /// The iOS its main executable was built for, when that is newer than `minimumOS`. iOS installs it all the same.
    public var builtForOS: String? = nil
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

extension Array where Element == PreflightCheck {
    var worst: PreflightCheck.Level {
        if contains(where: { $0.level == .blocker }) { return .blocker }
        if contains(where: { $0.level == .warning }) { return .warning }
        if contains(where: { $0.level == .info }) { return .info }
        return .ok
    }
}

/// Options the user can choose per app (remembered by the installed bundle ID: the original's for Customise,
/// the copy's own for Install a Copy). Every Info.plist edit they ask for happens in InfoPlistEditor.apply.
public struct SignOptions: Codable, Hashable, Sendable {
    public var bundleID: String?         // nil = keep original
    public var displayName: String?      // nil = keep original
    /// Canonical app explicitly authorised to use the profile ID. Only saved with that install.
    public var certificateApp: String? = nil
    /// A fresh occupancy check is required on every attempt, including retries.
    var replacingCertificateApp = false
    public var secondCopy: Bool = false  // install alongside an existing copy (changes bundle ID)
    public var removeExtensions: [String] = []
    /// Lower-case hex SHA-256 the downloaded IPA must match (from the app feed), checked before signing.
    /// nil = not known. Set per Get, never remembered.
    public var expectedSHA256: String? = nil

    // Customise. Defaults change nothing.
    public var version: String? = nil    // CFBundleShortVersionString, nil = keep
    /// A folder of loose PNGs under CustomIcon.root, nil = the app's own icon.
    public var iconID: String? = nil
    public var fileSharing = false       // UIFileSharingEnabled + UISupportsDocumentBrowser
    public var proMotion = false         // CADisableMinimumFrameDurationOnPhone
    public var gameMode = false          // GCSupportsGameMode
    public var liquidGlassOff = false    // UIDesignRequiresCompatibility, experimental
    /// false removes the app's CFBundleURLTypes (offered for copies). FastSign's own check scheme is added after.
    public var keepURLSchemes = true
    /// false strips aps-environment from every bundle. A changed bundle ID can't get notifications anyway.
    public var notifications = true
    /// The certificate picked for this app, nil = whichever one Library uses (AppModel.certificate(for:)).
    public var certificateID: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case bundleID, displayName, certificateApp, secondCopy, removeExtensions, expectedSHA256
        case version, iconID, fileSharing, proMotion, gameMode, liquidGlassOff, keepURLSchemes, notifications, certificateID
    }

    /// Every key optional, so options remembered by an older build still decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        certificateApp = try container.decodeIfPresent(String.self, forKey: .certificateApp)
        secondCopy = try container.decodeIfPresent(Bool.self, forKey: .secondCopy) ?? false
        removeExtensions = try container.decodeIfPresent([String].self, forKey: .removeExtensions) ?? []
        expectedSHA256 = try container.decodeIfPresent(String.self, forKey: .expectedSHA256)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        iconID = try container.decodeIfPresent(String.self, forKey: .iconID)
        fileSharing = try container.decodeIfPresent(Bool.self, forKey: .fileSharing) ?? false
        proMotion = try container.decodeIfPresent(Bool.self, forKey: .proMotion) ?? false
        gameMode = try container.decodeIfPresent(Bool.self, forKey: .gameMode) ?? false
        liquidGlassOff = try container.decodeIfPresent(Bool.self, forKey: .liquidGlassOff) ?? false
        keepURLSchemes = try container.decodeIfPresent(Bool.self, forKey: .keepURLSchemes) ?? true
        notifications = try container.decodeIfPresent(Bool.self, forKey: .notifications) ?? true
        certificateID = try container.decodeIfPresent(String.self, forKey: .certificateID)
    }

    /// Anything the user changed (the hash is per Get and doesn't count).
    public var isCustomised: Bool {
        var plain = SignOptions()
        plain.expectedSHA256 = expectedSHA256
        return self != plain
    }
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
    /// Signed and served on 127.0.0.1; FastSign is asking iOS to show Apple's prompt. Usually a second or less.
    case openingPrompt
    case waitingForApproval              // Apple's "would like to install" alert is up
    case installing(fraction: Double?)   // iOS is pulling the IPA / installing
    /// iOS has asked how big the app is and nothing since, as it does while other apps are installing or updating.
    /// Goes back to `.installing` once it starts.
    case waitingForIOS
    /// iOS has the whole update and isn't moving, as it does while the old copy of the app is open. Goes back to
    /// `.installing` if iOS moves again.
    case waitingForClose(fraction: Double?)
    /// `notes`: calm one-liners for the done screen ("Removed the widget: ..."), usually none.
    case done(seconds: Double, notes: [String] = [])
    case failed(InstallFailure)
}

/// What an install has to say about its signing besides the stages. Measured, never estimated.
public enum SigningNews: Equatable, Sendable {
    /// The app is here (downloaded, or tapped when it was imported) and signing begins.
    case began
    /// Burrow left the app to the classic signer, which takes longer.
    case classic
    /// Every file is signed. `seconds` counts from `began`, or is what it took when that was ahead of the tap.
    /// `files`: how many the app's seal lists.
    case signed(files: Int, seconds: Double)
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

    /// Import from any mix of files and links (see CertificateImportRequest). Never throws: every way it can go wrong
    /// is a `.problem` with copy and one fix; several equally good certificates come back as `.choose`.
    func importCertificate(_ request: CertificateImportRequest) async -> CertificateImportResult
    func setActive(_ certificate: Certificate)
    func remove(_ certificate: Certificate)
    func checkRevocation(_ certificate: Certificate) async -> Certificate

    /// Copies a user-provided IPA (security-scoped URL) into our container and inspects it.
    func importIPA(_ url: URL) async throws -> (local: URL, inspection: AppInspection)
    /// For Reinstall: the Imports/<folder> names Library records still point at. The first call also clears
    /// every other leftover import (launch); later calls just update what the next import keeps.
    func keepImports(_ folders: Set<String>)
    func inspect(_ localIPA: URL) async throws -> AppInspection

    // `certificateID` below is the certificate to sign with; nil, or one that isn't here, is the active one.

    /// Plain checks for this app with that certificate.
    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String,
                   certificateID: String?) async -> [PreflightCheck]

    /// Signs a local IPA that is on screen before the tap, with the options the tap would use. Best effort.
    func signAhead(_ ipa: URL, options: SignOptions, certificateID: String?) async

    /// Download if needed, sign on device, serve on 127.0.0.1, open the itms-services URL, watch to the end.
    /// Returns a stream of stages; the last element is .done or .failed.
    func install(_ source: AppSource, title: String, options: SignOptions, certificateID: String?) -> AsyncStream<InstallStage>
    func cancel()
    /// Told about the signing of the install that is running.
    var onSigning: ((SigningNews) -> Void)? { get set }
    /// The share of the app Burrow has hashed so far, which is most of its work. nil when it has none open.
    var hashed: @Sendable () -> Double? { get }
    /// Open Apple's install prompt again (it was dismissed or never noticed). No-op once iOS is fetching the app.
    func reopenPrompt()

    /// Is this bundle ID installed (best effort, private API with fallbacks)?
    func isInstalled(bundleID: String) -> Bool
    func open(bundleID: String) -> Bool

    /// What the newest install puts on the phone, known once its app is signed.
    var lastReceipt: InstallReceipt? { get }

    /// What has been recorded about the newest install, live while it runs (Copy Log).
    var lastAttempt: InstallAttempt? { get }
    /// Installs that ended without the app and have landed since, each returned once.
    func lateLandings() -> [InstallAttempt]
}

/// The installed app as signed: its real bundle ID (the IPA's own, or the one Customise chose) and the private URL
/// scheme the engine added to see it land (fsck00 to fsck19). The scheme answers `canOpenURL` for as long as
/// that copy is on the phone, which is public API, so the Library can tell installed from deleted without
/// LSApplicationWorkspace.
public struct InstallReceipt: Equatable, Sendable {
    public var bundleID: String
    public var checkScheme: String?
    /// The done screen's notes.
    public var notes: [String]
    /// The libraries that came with the app (TweakLine.names).
    public var inside: [String]?
    public init(bundleID: String, checkScheme: String?, notes: [String] = [], inside: [String]? = nil) {
        self.bundleID = bundleID
        self.checkScheme = checkScheme
        self.notes = notes
        self.inside = inside
    }
}

// MARK: - Certificate import

/// What to import. Files and links can be mixed and arrive in parts: send everything picked so far each time.
public struct CertificateImportRequest: Sendable, Equatable {
    /// .zip (nested too), .p12/.pfx, .mobileprovision, .esigncert, .pem/.cer, .txt notes: sorted by content.
    public var files: [URL]
    /// fastsign://import-certificate or feather://import-certificate, ?p12=&mobileprovision=&password= (base64).
    /// The link carries the files: nothing is fetched.
    public var links: [URL]
    /// What the user typed, nil before we asked.
    public var password: String?
    /// A CertificateCandidate.id from `.choose` (or from a report's alternatives) to use that one.
    public var choice: String?
    /// Carry on without a .p12 that is still locked (offered when `problem.canSkip`).
    public var skipLocked: Bool
    /// Passwords known up front (a pre-loaded certificate's cert.txt), tried like a link's password.
    public var passwords: [String]

    public init(files: [URL] = [], links: [URL] = [], password: String? = nil, choice: String? = nil,
                skipLocked: Bool = false, passwords: [String] = []) {
        self.files = files
        self.links = links
        self.password = password
        self.choice = choice
        self.skipLocked = skipLocked
        self.passwords = passwords
    }
}

public enum CertificateImportResult: Sendable, Equatable {
    /// Saved (or already there) and ready to sign.
    case ready(Certificate, CertificateImportReport)
    /// Several certificates in the files would work equally well. Best first; send one back as `choice`.
    /// The live engine adds them all and uses the recommended one, so this comes up only if that pick still isn't one.
    case choose([CertificateCandidate], CertificateImportFound)
    /// Something is missing or wrong. Nothing was saved.
    case problem(CertificateImportProblem)
}

public struct CertificateImportReport: Sendable, Equatable {
    public enum Outcome: String, Sendable { case added, alreadyAdded, profileUpdated }
    public var outcome: CertificateImportReport.Outcome
    public var notes: [CertificateImportNote]
    /// The other pairs found in the files, best first, each with its blocker if it has one.
    public var alternatives: [CertificateCandidate]
    public var found: CertificateImportFound
    /// Other usable certificates from the same files, saved too (not made active).
    public var alsoAdded: [Certificate] = []
}

/// Something worth one line under a certificate that did import.
public struct CertificateImportNote: Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        case expiresSoon, revocationNotChecked, deviceNotChecked, passwordFound, otherPairs, alsoAdded
    }
    public var kind: CertificateImportNote.Kind
    public var text: String
    public var id: String { kind.rawValue }
}

/// What the files held, so the UI can show what it already has and ask only for what is missing.
public struct CertificateImportFound: Sendable, Equatable {
    public enum PasswordSource: String, Sendable { case none, typed, file, link, common }
    public var p12: String?              // "dist/cert.p12" (last folder and the file name)
    public var profile: String?
    public var password: CertificateImportFound.PasswordSource?   // set once a .p12 has opened
    public var p12Count = 0
    public var profileCount = 0
    public init(p12: String? = nil, profile: String? = nil, password: CertificateImportFound.PasswordSource? = nil,
                p12Count: Int = 0, profileCount: Int = 0) {
        self.p12 = p12; self.profile = profile; self.password = password
        self.p12Count = p12Count; self.profileCount = profileCount
    }
}

/// One certificate + profile pair found in the files.
public struct CertificateCandidate: Sendable, Equatable, Identifiable {
    public var id: String                // leaf SHA-256 + "." + profile UUID
    public var name: String              // "Jane Appleseed" (CN without "iPhone Distribution: " and the team)
    public var commonName: String
    public var teamID: String
    public var teamName: String
    public var kind: Certificate.Kind
    public var expires: Date             // earlier of certificate and profile
    public var deviceCount: Int?         // nil for enterprise (all devices)
    public var includesThisDevice: Bool?
    public var revoked: Bool?
    public var p12File: String
    public var profileFile: String
    public var profileName: String
    public var recommended: Bool
    public var blocker: CertificateImportProblem.Kind?   // nil = usable
}

public struct CertificateImportProblem: Error, Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        // Something to add
        case needsProfile, needsP12, needsPassword, wrongPassword
        // The pair
        case mismatch, deviceNotIncluded, revoked, certificateExpired, profileExpired, notYetValid,
             appStoreProfile, wrongPlatform
        // The files
        case notACertificate, certificateWithoutKey, damagedP12, unsupportedP12, damagedProfile,
             profileNotFromApple, encryptedZip, damagedZip, tooLarge, unreadableFile
        // Links and saving
        case linkExpired, linkInvalid, linkUnreachable, couldNotSave
    }
    public var kind: CertificateImportProblem.Kind
    public var title: String             // "Wrong password"
    public var message: String           // one or two plain sentences
    public var fix: String               // the one thing to do
    public var file: String?             // the file it is about, "dist/cert.p12"
    public var date: Date?               // expiry or revocation date when relevant
    public var found: CertificateImportFound
    /// needsPassword only: a usable pair exists without the locked .p12 (send skipLocked to use it).
    public var canSkip = false
    /// The pair the problem is about (a blocked pair), or for needsPassword with canSkip the pair that would be
    /// used without the locked .p12, so the blank pass can show the holder and type. nil when no pair is known.
    public var candidate: CertificateCandidate? = nil

    /// Keep what was picked and ask for more (true), or start again (false).
    public var keepsFiles: Bool {
        switch kind {
        case .needsProfile, .needsP12, .needsPassword, .wrongPassword, .mismatch: true
        default: false
        }
    }
}

/// The only server FastSign talks to for installs: a stateless manifest echo on fastsign.dev.
/// It only accepts IPA URLs on http://127.0.0.1, so it can't be used to install anything remote.
/// A second host runs the same Worker code for when fastsign.dev is blocked (DNS filters, school or work
/// Wi-Fi): the app checks the primary just before opening Apple's prompt and quietly uses the fallback if it fails.
public enum ManifestEndpoint {
    public static let base = URL(string: "https://fastsign.dev/local/manifest.plist")!
    public static let fallback = URL(string: "https://get.kitty.delivery/local/manifest.plist")!
    /// Static asset on the primary host for connectivity preflight without invoking the manifest Worker.
    public static let reachabilityProbe = URL(string: "https://fastsign.dev/ios/latest.json")!

    /// What probing the manifest hosts found: a working manifest, a validation rejection (HTTP 400 from
    /// every host), or fallback to the primary's URL when the network couldn't be checked.
    public enum Probe: Sendable {
        case reachable(itms: URL, host: String, base: URL)
        case unchecked(itms: URL, host: String, base: URL)
        case rejected(status: Int)
    }

    /// The manifest version the Worker accepts: trimmed, at most 64 ASCII characters, starting with a letter or
    /// digit and using only the Worker's allowed set. Anything else falls back to "1.0". This only affects the
    /// manifest's metadata; the signed app's Info.plist version is left alone.
    public static func sanitiseManifestVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64,
              let first = trimmed.unicodeScalars.first, isASCIIAlphanumeric(first),
              trimmed.unicodeScalars.allSatisfy(isAllowedVersionScalar)
        else { return "1.0" }
        return trimmed
    }

    /// The manifest title the Worker accepts: control and format/bidi characters removed (newlines and tabs
    /// become spaces), trimmed, at most 64 characters, and "App" when nothing is left.
    public static func sanitiseManifestTitle(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            switch scalar.properties.generalCategory {
            case .control:
                if value == 0x09 || value == 0x0A || value == 0x0B || value == 0x0C || value == 0x0D {
                    scalars.append(" ")
                }
            case .lineSeparator, .paragraphSeparator:
                scalars.append(" ")
            case .format, .privateUse, .surrogate, .unassigned:
                break
            case .spaceSeparator,
                 .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .nonspacingMark, .spacingMark, .enclosingMark,
                 .decimalNumber, .letterNumber, .otherNumber,
                 .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                scalars.append(scalar)
            @unknown default:
                break
            }
        }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "App" }
        var out = ""
        var count = 0
        for character in trimmed {
            let size = character.unicodeScalars.count
            if count + size > 64 { break }
            out.append(character)
            count += size
        }
        let limited = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? "App" : limited
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
    }

    private static func isAllowedVersionScalar(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value < 0x80 else { return false }
        let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._+-~ ()"
        return allowed.unicodeScalars.contains(scalar)
    }

    /// Probes the manifest hosts (primary, then fallback). If both answer HTTP 400 the request itself was
    /// rejected, so the caller can fail fast instead of opening a doomed itms-services link.
    public static func reachableItmsURL(ipa: URL, bundleID: String, version: String, title: String,
                                        nonce: String) async -> Probe {
        var bases = [base, fallback]
        #if DEBUG
        if UserDefaults.standard.string(forKey: "dev.fastsign.manifestHost") == "fallback" { bases = [fallback] }
        #endif
        var statuses: [Int] = []
        for host in bases {
            var request = URLRequest(url: manifestURL(base: host, ipa: ipa, bundleID: bundleID, version: version,
                                                      title: title, nonce: nonce), timeoutInterval: 4)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            if let (data, response) = try? await URLSession.shared.data(for: request) {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200, String(decoding: data.prefix(512), as: UTF8.self).contains("<plist") {
                    return .reachable(itms: itmsURL(ipa: ipa, bundleID: bundleID, version: version, title: title,
                                                    nonce: nonce, base: host),
                                      host: host.host ?? "", base: host)
                }
                statuses.append(status)
            }
        }
        if statuses.count == bases.count, !statuses.isEmpty, statuses.allSatisfy({ $0 == 400 }) {
            return .rejected(status: 400)
        }
        return .unchecked(itms: itmsURL(ipa: ipa, bundleID: bundleID, version: version, title: title, nonce: nonce,
                                        base: bases[0]),
                          host: (bases[0].host ?? "") + " (unchecked)", base: bases[0])
    }

    static func manifestURL(base: URL, ipa: URL, bundleID: String, version: String, title: String, nonce: String) -> URL {
        let version = sanitiseManifestVersion(version)
        let title = sanitiseManifestTitle(title)
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            .init(name: "u", value: ipa.absoluteString),
            .init(name: "b", value: bundleID),
            .init(name: "v", value: version),
            .init(name: "t", value: title),
            .init(name: "n", value: nonce),
        ]
        // URLComponents leaves "+" alone, which the Worker would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// itms-services URL for an IPA served by our local server.
    public static func itmsURL(ipa: URL, bundleID: String, version: String, title: String, nonce: String,
                               base: URL = base) -> URL {
        // The manifest URL itself must be percent-encoded inside the itms-services query.
        let manifest = manifestURL(base: base, ipa: ipa, bundleID: bundleID, version: version, title: title,
                                   nonce: nonce).absoluteString
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed)!
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")!
    }
}
