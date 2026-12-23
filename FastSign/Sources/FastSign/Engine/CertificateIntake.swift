// Certificate intake: any mix of files and links in, one decision out.
// Pure logic over bytes: no disk, no network, no Keychain, so it runs in tools/cert-linux.

import Foundation

/// One file as the intake sees it: where it came from ("seller.zip/dist/cert.p12") and its bytes.
struct IntakeFile: Sendable {
    var path: String
    var data: Data
    /// "dist/cert.p12": the last folder and the file name, as shown to people.
    var shortName: String {
        let parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        return String(parts.suffix(2).joined(separator: "/").suffix(80))
    }
    var fileName: String { path.split(separator: "/").last.map(String.init) ?? path }
    var ext: String { (fileName as NSString).pathExtension.lowercased() }
}

/// "iPad" or "iPhone" for this file's copy (Views' Device.name isn't built into tools/cert-linux). From the
/// hardware model, so it's right off the main actor too; anything else (a Linux test host) reads as iPhone.
private let deviceName: String = {
    var system = utsname()
    uname(&system)
    let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return machine.hasPrefix("iPad") ? "iPad" : "iPhone"
}()

enum CertificateIntake {

    static let maxInputBytes = 32 << 20
    static let maxZipEntries = 400
    static let maxZipTotal = 48 << 20
    static let maxIdentityBytes = 512 << 10
    static let maxProfileBytes = 2 << 20
    static let maxNoteBytes = 4 << 10
    static let maxTextBytes = 64 << 10          // a base64 .p12 in a text file
    static let maxNestedZip = 16 << 20
    static let maxZipDepth = 2
    static let maxIdentities = 8
    static let maxProfiles = 8
    static let maxPasswords = 40
    static let soonDays = 7

    static let commonPasswords = ["", "1", "2", "123", "1234", "12345", "123456", "12345678", "111111", "0000",
                                  "password"]

    // MARK: - Gather

    struct Inputs: Sendable {
        var identities: [IntakeFile] = []    // p12, PEM, base64 p12, or anything named .p12/.pfx
        var profiles: [IntakeFile] = []
        var bareCertificates: [IntakeFile] = []
        var notes: [String] = []
        var nameHints: [String] = []         // passwords found in file and folder names
        var linkPasswords: [String] = []
        var sawArchive = false
        var seen: [String] = []              // every file looked at (for "nothing found in x.zip")
        var problems: [CertificateImportProblem.Kind: String] = [:]   // kind -> file
    }

    static func gather(_ files: [IntakeFile], linkPasswords: [String] = []) -> Inputs {
        var inputs = Inputs()
        inputs.linkPasswords = linkPasswords
        var budget = maxZipTotal
        for file in files { add(file, depth: 0, into: &inputs, budget: &budget) }
        return inputs
    }

    static func isJunk(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.contains(where: { $0 == "__MACOSX" }) { return true }
        guard let name = parts.last else { return true }
        return name.hasPrefix("._") || name == ".DS_Store" || name == "Thumbs.db" || name == "desktop.ini"
    }

    private static func add(_ file: IntakeFile, depth: Int, into inputs: inout Inputs, budget: inout Int) {
        if isJunk(file.path) { return }
        inputs.seen.append(file.shortName)
        inputs.nameHints += passwordHints(fromPath: file.path)
        let data = file.data
        if ZipFile.looksLikeZip(data) {
            inputs.sawArchive = true
            guard depth < maxZipDepth else { return }
            switch ZipFile.read(data, want: { name, size in wantedSize(name: name, size: size) }, budget: &budget) {
            case .failure(let kind): inputs.problems[kind] = inputs.problems[kind] ?? file.shortName
            case .success(let entries):
                for entry in entries {
                    add(IntakeFile(path: file.path + "/" + entry.name, data: entry.data), depth: depth + 1, into: &inputs,
                        budget: &budget)
                }
                // Names of entries we didn't read can still carry the password ("password 1234/").
                for name in ZipFile.names(data) where !isJunk(name) {
                    inputs.nameHints += passwordHints(fromPath: name)
                }
            }
            return
        }
        let ext = file.ext
        if CertCrypto.isPKCS12(data) || ext == "p12" || ext == "pfx" {
            if inputs.identities.count < maxIdentities, data.count <= maxIdentityBytes { inputs.identities.append(file) }
            else if data.count > maxIdentityBytes { inputs.problems[.tooLarge] = file.shortName }
            return
        }
        if looksLikeProfile(data) || ext == "mobileprovision" || ext == "provisionprofile" {
            if inputs.profiles.count < maxProfiles, data.count <= maxProfileBytes { inputs.profiles.append(file) }
            else if data.count > maxProfileBytes { inputs.problems[.tooLarge] = file.shortName }
            return
        }
        if CertCrypto.isX509(data) {
            inputs.bareCertificates.append(file)
            return
        }
        if data.count <= maxTextBytes, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            if text.contains("-----BEGIN ") && (text.contains("PRIVATE KEY-----") || text.contains("CERTIFICATE-----")) {
                if inputs.identities.count < maxIdentities { inputs.identities.append(file) }
                return
            }
            if looksLikeBase64(text) && data.count >= 1024 {
                // A .p12 pasted as base64. fs_identity_open decodes it; anything else fails as "not a certificate".
                if inputs.identities.count < maxIdentities { inputs.identities.append(file) }
                return
            }
            if data.count <= maxNoteBytes, ["txt", "text", "md", "rtf", ""].contains(ext) || file.fileName.lowercased().contains("pass") {
                inputs.notes.append(text)
                // A note named like the password ("1234.txt") is worth one try.
                let base = (file.fileName as NSString).deletingPathExtension
                if !base.isEmpty, base.count <= 32, !base.contains(" "), !boringNames.contains(base.lowercased()) {
                    inputs.nameHints.append(base)
                }
            }
        }
    }

    private static let boringNames: Set<String> = ["password", "passwords", "pass", "pw", "readme", "read me", "info",
                                                   "note", "notes", "certificate", "cert", "certs", "license", "mk"]

    /// How much of a zip entry to read: 0 = skip.
    static func wantedSize(name: String, size: Int) -> Int {
        if isJunk(name) || name.hasSuffix("/") { return 0 }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "p12", "pfx": return maxIdentityBytes
        case "mobileprovision", "provisionprofile": return maxProfileBytes
        case "zip", "esigncert": return maxNestedZip
        case "pem", "cer", "crt", "der", "key": return maxTextBytes
        case "txt", "text", "md", "rtf", "": return maxTextBytes
        default:
            // Unknown extensions: read small files and sniff them (a profile saved without its extension).
            return size <= maxProfileBytes ? maxProfileBytes : 0
        }
    }

    static func looksLikeProfile(_ d: Data) -> Bool {
        guard d.count > 64, d.count <= maxProfileBytes else { return false }
        let hasPlist = d.range(of: Data("</plist>".utf8)) != nil
        let hasCerts = d.range(of: Data("DeveloperCertificates".utf8)) != nil
        return hasPlist && hasCerts
    }

    private static func looksLikeBase64(_ s: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_ \r\n\t")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: - Passwords

    /// The bot's note parser: per line (first 12), the text after a label (":", "=", "："), the whole line when it
    /// has no spaces, and the last word. Plus the first word after a label and quotes stripped.
    static func passwordsFromNotes(_ notes: [String]) -> [String] {
        var found: [String] = []
        for note in notes {
            let lines = note.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(12)
            for line in lines {
                if let label = line.range(of: #"[:：=]\s*(\S.*)$"#, options: .regularExpression) {
                    var after = String(line[label]).dropFirst().trimmingCharacters(in: .whitespaces)
                    if after.hasPrefix(":") || after.hasPrefix("=") { after = String(after.dropFirst()).trimmingCharacters(in: .whitespaces) }
                    found.append(after)
                    if let first = after.split(separator: " ").first { found.append(String(first)) }
                }
                if !line.contains(where: \.isWhitespace) { found.append(line) }
                if let last = line.split(whereSeparator: \.isWhitespace).last { found.append(String(last)) }
            }
        }
        var candidates: [String] = []
        for candidate in found {
            candidates.append(candidate)
            let stripped = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`“”‘’<>[]()"))
            if stripped != candidate { candidates.append(stripped) }
        }
        return candidates.filter { !$0.isEmpty && $0.count <= 64 }
    }

    /// "Password 1234/", "pass-abc.txt", "mk 1", "密码：1": passwords in names.
    static func passwordHints(fromPath path: String) -> [String] {
        let pattern = #"(?i)(?:password|passwd|pass|pwd|pw|mật khẩu|mat khau|mk|密码|密碼)\s*[-_:=：#]?\s*([^\s/\\]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var hints: [String] = []
        let nsPath = path as NSString
        for match in regex.matches(in: path, range: NSRange(location: 0, length: nsPath.length)) where match.numberOfRanges > 1 {
            var value = nsPath.substring(with: match.range(at: 1))
            for ext in [".txt", ".p12", ".pfx", ".zip", ".mobileprovision", ".text"] where value.lowercased().hasSuffix(ext) {
                value = String(value.dropLast(ext.count))
            }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;"))
            if !value.isEmpty, value.count <= 64, !["word", "word.txt", "txt"].contains(value.lowercased()) { hints.append(value) }
        }
        return hints
    }

    // MARK: - Analyse (unlock every .p12, read every profile, pair them)

    struct Identity: Sendable {
        var file: IntakeFile
        var password: String
        var source: CertificateImportFound.PasswordSource
        var leafDER: Data
        var issuerDER: Data?
        var p12: Data                        // re-exported under the analysis export password
        var spki: String
        var info: P12Identity                // CN, serial, OCSP URL, sha256, dates, built-in issuer
    }

    struct ReadProfile: @unchecked Sendable {
        var file: IntakeFile
        var profile: ProvisioningProfile
        var appleSigned: Bool
        var certDERs: Set<Data>
        var certSPKIs: Set<String>
    }

    struct Pair: Sendable {
        var identity: Identity
        var profile: ReadProfile
        var id: String { identity.info.sha256 + "." + profile.profile.uuid }
    }

    struct Analysis: Sendable {
        var inputs: Inputs
        var opened: [Identity] = []
        var locked: [IntakeFile] = []
        var unusable: [(IntakeFile, CertificateImportProblem.Kind)] = []   // p12 candidates that aren't identities
        var profiles: [ReadProfile] = []
        var badProfiles: [(IntakeFile, CertificateImportProblem.Kind)] = []
        var pairs: [Pair] = []
        var sameKeyOnly = false              // a profile lists another certificate with the same key
        var typed: String?
    }

    /// Tries every password on every .p12 and pairs them with every profile by exact certificate.
    /// `trustRootPEM` adds a root for the profile signature check (tests only).
    static func analyse(_ inputs: Inputs, typed: String?, exportPassword: String, trustRootPEM: String? = nil) -> Analysis {
        var analysis = Analysis(inputs: inputs)
        analysis.typed = typed

        // Password ladder: typed, from links, from notes and names, then common ones.
        var ladder: [(String, CertificateImportFound.PasswordSource)] = []
        var seen = Set<String>()
        func push(_ password: String, _ source: CertificateImportFound.PasswordSource) {
            guard ladder.count < maxPasswords, seen.insert(password).inserted else { return }
            ladder.append((password, source))
        }
        if let typed { push(typed, .typed) }
        inputs.linkPasswords.forEach { push($0, .link) }
        passwordsFromNotes(inputs.notes).forEach { push($0, .file) }
        inputs.nameHints.forEach { push($0, .file) }
        commonPasswords.forEach { push($0, .common) }

        // Likeliest first (dist/ before dev/), so a refusal names the file a person expects.
        let candidates = inputs.identities.sorted { nameHint($0.path) > nameHint($1.path) }
        for file in candidates {
            var outcome: CertificateImportProblem.Kind? = .needsPassword
            for (password, source) in ladder {
                switch CertCrypto.open(file.data, password: password, exportPassword: exportPassword) {
                case .opened(let opened):
                    if let info = ZS.certInfo(opened.leafDER) {
                        analysis.opened.append(Identity(file: file, password: password, source: source, leafDER: opened.leafDER,
                                                        issuerDER: opened.issuerDER ?? info.issuerDER, p12: opened.p12,
                                                        spki: opened.spkiSHA256, info: info))
                        outcome = nil
                    } else {
                        outcome = .damagedP12
                    }
                case .needsPassword, .wrongPassword: continue
                case .notIdentity: outcome = .notACertificate
                case .noKey: outcome = .certificateWithoutKey
                case .keyMismatch, .failed: outcome = .damagedP12
                case .unsupported: outcome = .unsupportedP12
                }
                break
            }
            if outcome == .needsPassword { analysis.locked.append(file) }
            else if let outcome { analysis.unusable.append((file, outcome)) }
        }

        for file in inputs.profiles {
            guard let profile = try? ProvisioningProfile(data: file.data) else {
                analysis.badProfiles.append((file, .damagedProfile))
                continue
            }
            let signed = CertCrypto.appleSigned(file.data, extraRootPEM: trustRootPEM)
            analysis.profiles.append(ReadProfile(file: file, profile: profile, appleSigned: signed,
                                                 certDERs: Set(profile.developerCertificates),
                                                 certSPKIs: Set(profile.developerCertificates.compactMap(CertCrypto.spkiSHA256))))
        }
        // Same UUID twice (the profile at the top and again in a folder): keep one.
        var uuids = Set<String>()
        analysis.profiles = analysis.profiles.filter { $0.profile.uuid.isEmpty || uuids.insert($0.profile.uuid).inserted }

        // The same certificate in two files (cert.p12 and dist/cert.p12): keep one.
        var leaves = Set<String>()
        analysis.opened = analysis.opened.filter { leaves.insert($0.info.sha256).inserted }

        for identity in analysis.opened {
            for profile in analysis.profiles {
                if profile.certDERs.contains(identity.leafDER) { analysis.pairs.append(Pair(identity: identity, profile: profile)) }
                else if profile.certSPKIs.contains(identity.spki) { analysis.sameKeyOnly = true }
            }
        }
        return analysis
    }

    static func nameHint(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.range(of: #"dist|ad[-_ ]?hoc|release|prod"#, options: .regularExpression) != nil { return 1 }
        if lower.range(of: #"dev|debug"#, options: .regularExpression) != nil { return -1 }
        return 0
    }

    // MARK: - Decide

    struct Revocation: Sendable, Equatable {
        var revoked: Bool?                   // nil = Apple didn't answer
        var revokedAt: Date?
    }

    struct Context: Sendable {
        var now = Date()
        var device = DeviceContext.unknown
        var revocation: [String: Revocation] = [:]   // by leaf SHA-256
    }

    enum Decision: Sendable {
        case ready(Pair, CertificateImportFound, notes: [CertificateImportNote], alternatives: [CertificateCandidate])
        case choose([CertificateCandidate], CertificateImportFound)
        case problem(CertificateImportProblem)
    }

    struct Evaluated: Sendable {
        var pair: Pair
        var blockers: [CertificateImportProblem.Kind]
        var includes: Bool?
        var revocation: Revocation?
        var expires: Date
        var kind: Certificate.Kind
        /// Higher is better, compared left to right.
        var rank: [Double]
    }

    static func evaluate(_ pair: Pair, _ ctx: Context) -> Evaluated {
        let profile = pair.profile.profile
        let info = pair.identity.info
        let revocation = ctx.revocation[info.sha256]
        let includes = ctx.device.includes(profile)
        let kind = profile.kind(leafCommonName: info.commonName)
        var blockers: [CertificateImportProblem.Kind] = []
        let appStore = !profile.provisionsAllDevices && profile.devices.isEmpty
        if appStore { blockers.append(.appStoreProfile) }
        if !profile.isForIOS { blockers.append(.wrongPlatform) }
        if !pair.profile.appleSigned { blockers.append(.profileNotFromApple) }
        if revocation?.revoked == true { blockers.append(.revoked) }
        if info.notAfter <= ctx.now { blockers.append(.certificateExpired) }
        else if profile.expiration <= ctx.now { blockers.append(.profileExpired) }
        if info.notBefore > ctx.now.addingTimeInterval(300) { blockers.append(.notYetValid) }
        if includes == false && !appStore { blockers.append(.deviceNotIncluded) }

        let usable = !(appStore || !profile.isForIOS || !pair.profile.appleSigned)
        let live = !blockers.contains(where: { [.certificateExpired, .profileExpired, .notYetValid].contains($0) })
        let notRevoked = revocation?.revoked != true
        let device: Double = includes == true ? 2 : (includes == nil ? 1 : 0)
        let notDev: Double = (profile.getTaskAllow && !profile.provisionsAllDevices) ? 0 : 1
        let hint = Double(nameHint(pair.profile.file.path) + nameHint(pair.identity.file.path))
        let expires = min(profile.expiration, info.notAfter)
        return Evaluated(pair: pair, blockers: blockers, includes: includes, revocation: revocation, expires: expires, kind: kind,
                         rank: [usable ? 1 : 0, live ? 1 : 0, notRevoked ? 1 : 0, device, notDev, hint,
                                expires.timeIntervalSince1970])
    }

    static func better(_ lhs: Evaluated, _ rhs: Evaluated) -> Bool {
        for (x, y) in zip(lhs.rank, rhs.rank) where x != y { return x > y }
        return lhs.pair.id < rhs.pair.id
    }

    static func decide(_ analysis: Analysis, _ ctx: Context, choice: String? = nil, skipLocked: Bool = false) -> Decision {
        var found = CertificateImportFound(
            p12: (analysis.opened.first?.file ?? analysis.locked.first ?? analysis.inputs.identities.first)?.shortName,
            profile: (analysis.profiles.first?.file ?? analysis.inputs.profiles.first)?.shortName,
            password: analysis.opened.first.map { $0.source },
            p12Count: analysis.inputs.identities.count, profileCount: analysis.inputs.profiles.count)

        func problem(_ kind: CertificateImportProblem.Kind, file: String? = nil, date: Date? = nil, canSkip: Bool = false,
                     detail: Copy.Detail = .init(), candidate: CertificateCandidate? = nil) -> Decision {
            var result = Copy.problem(kind, file: file, date: date, found: found, canSkip: canSkip, detail: detail)
            result.candidate = candidate
            return .problem(result)
        }
        func askPassword(canSkip: Bool, fallback: CertificateCandidate? = nil) -> Decision {
            found.password = nil
            found.p12 = analysis.locked.first?.shortName ?? found.p12
            return problem(analysis.typed == nil ? .needsPassword : .wrongPassword, file: found.p12, canSkip: canSkip, candidate: fallback)
        }
        func ownProblem() -> Decision {
            // The .p12 candidates that aren't usable, worst news first.
            for worst in [CertificateImportProblem.Kind.unsupportedP12, .damagedP12, .certificateWithoutKey, .notACertificate] {
                if let (file, _) = analysis.unusable.first(where: { $0.1 == worst }) {
                    let kind: CertificateImportProblem.Kind = (worst == .notACertificate && ["p12", "pfx"].contains(file.ext)) ? .damagedP12 : worst
                    found.p12 = file.shortName
                    return problem(kind, file: file.shortName)
                }
            }
            return problem(.notACertificate, file: analysis.inputs.seen.first)
        }

        // Nothing paired: say exactly what's missing or wrong.
        if analysis.pairs.isEmpty {
            let fileProblem = [CertificateImportProblem.Kind.encryptedZip, .damagedZip, .tooLarge, .unreadableFile]
                .first { analysis.inputs.problems[$0] != nil }
            if analysis.inputs.identities.isEmpty && analysis.inputs.profiles.isEmpty {
                if let fileProblem { return problem(fileProblem, file: analysis.inputs.problems[fileProblem]) }
                if let cer = analysis.inputs.bareCertificates.first { return problem(.certificateWithoutKey, file: cer.shortName) }
                return problem(.notACertificate, file: analysis.inputs.seen.first)
            }
            if analysis.inputs.profiles.isEmpty {
                if analysis.opened.isEmpty && analysis.locked.isEmpty { return ownProblem() }
                return problem(.needsProfile, file: found.p12)
            }
            if analysis.inputs.identities.isEmpty {
                if let fileProblem { return problem(fileProblem, file: analysis.inputs.problems[fileProblem]) }
                if let cer = analysis.inputs.bareCertificates.first { return problem(.certificateWithoutKey, file: cer.shortName) }
                if analysis.profiles.isEmpty, let (file, kind) = analysis.badProfiles.first { return problem(kind, file: file.shortName) }
                return problem(.needsP12, file: found.profile)
            }
            if analysis.opened.isEmpty {
                if !analysis.locked.isEmpty { return askPassword(canSkip: false) }
                return ownProblem()
            }
            if analysis.profiles.isEmpty, let (file, kind) = analysis.badProfiles.first {
                found.profile = file.shortName
                return problem(kind, file: file.shortName)
            }
            if !analysis.locked.isEmpty { return askPassword(canSkip: false) }
            return problem(.mismatch, file: found.profile, detail: .init(renewed: analysis.sameKeyOnly))
        }

        let all = analysis.pairs.map { evaluate($0, ctx) }.sorted(by: better)
        let viable = all.filter { $0.blockers.isEmpty }

        func candidates(_ list: [Evaluated], recommended: String?) -> [CertificateCandidate] {
            list.map { candidate($0, recommended: $0.pair.id == recommended) }
        }
        func ready(_ chosen: Evaluated) -> Decision {
            found.p12 = chosen.pair.identity.file.shortName
            found.profile = chosen.pair.profile.file.shortName
            found.password = chosen.pair.identity.source
            let others = all.filter { $0.pair.id != chosen.pair.id }
            return .ready(chosen.pair, found, notes: notes(chosen, ctx, others: others.count),
                          alternatives: candidates(others, recommended: nil))
        }
        func blocked(_ chosen: Evaluated) -> Decision {
            found.p12 = chosen.pair.identity.file.shortName
            found.profile = chosen.pair.profile.file.shortName
            found.password = chosen.pair.identity.source
            let blocker = chosen.blockers[0]
            let date: Date? = switch blocker {
            case .revoked: chosen.revocation?.revokedAt
            case .certificateExpired: chosen.pair.identity.info.notAfter
            case .profileExpired: chosen.pair.profile.profile.expiration
            case .notYetValid: chosen.pair.identity.info.notBefore
            default: nil
            }
            let file = [.profileExpired, .appStoreProfile, .wrongPlatform, .profileNotFromApple, .deviceNotIncluded]
                .contains(blocker) ? found.profile : found.p12
            return problem(blocker, file: file, date: date,
                           detail: .init(deviceCount: chosen.pair.profile.profile.devices.count,
                                         platforms: chosen.pair.profile.profile.platforms),
                           candidate: candidate(chosen, recommended: false))
        }

        if let choice, let picked = all.first(where: { $0.pair.id == choice }) {
            return picked.blockers.isEmpty ? ready(picked) : blocked(picked)
        }

        // A locked .p12 may be the better certificate: a distribution profile nobody matched yet (bot rule), or
        // nothing usable without it.
        if !analysis.locked.isEmpty && !skipLocked {
            let pairedUUIDs = Set(analysis.pairs.map { $0.profile.profile.uuid })
            let unmatched = analysis.profiles.filter { !pairedUUIDs.contains($0.profile.uuid) && $0.profile.isForIOS &&
                ($0.profile.provisionsAllDevices || !$0.profile.devices.isEmpty) }
            let bestIsDev = viable.first.map { $0.rank[4] == 0 } ?? true
            let unmatchedNonDev = unmatched.contains { !$0.profile.getTaskAllow || $0.profile.provisionsAllDevices }
            if viable.isEmpty && !unmatched.isEmpty { return askPassword(canSkip: false) }
            if let best = viable.first, bestIsDev && unmatchedNonDev {
                return askPassword(canSkip: true, fallback: candidate(best, recommended: true))
            }
        }

        guard let best = viable.first else { return blocked(all[0]) }

        // Two different certificates that are equally right for this iPhone: let the person pick.
        if let second = viable.dropFirst().first(where: { $0.pair.identity.info.sha256 != best.pair.identity.info.sha256 }),
           second.rank[3] == best.rank[3], second.rank[4] == best.rank[4] {
            let distinct = viable.reduce(into: [Evaluated]()) { acc, evaluated in
                if !acc.contains(where: { $0.pair.identity.info.sha256 == evaluated.pair.identity.info.sha256 }) { acc.append(evaluated) }
            }
            found.password = best.pair.identity.source
            return .choose(candidates(distinct, recommended: best.pair.id), found)
        }
        return ready(best)
    }

    /// The stored certificate `cert` is a newer (or edited) copy of, nil when it belongs beside what's there.
    /// Apple gives a profile a new UUID every time it's renewed or edited, so the UUID alone can't tell. The same
    /// type and App ID with either the same name or the same permissions is the same profile. Anything else is
    /// kept: a pass too many is easily removed, a replaced one is gone.
    static func stored(_ cert: Certificate, in existing: [Certificate]) -> Certificate? {
        let same = existing.filter { $0.leafID == cert.leafID }
        if let uuid = cert.profileUUID, !uuid.isEmpty, let exact = same.first(where: { $0.profileUUID == uuid }) { return exact }
        let alike = same.filter {
            $0.teamID == cert.teamID && $0.kind == cert.kind && $0.applicationIdentifier == cert.applicationIdentifier
        }
        if let name = cert.profileName, !name.isEmpty, let named = alike.first(where: { $0.profileName == name }) { return named }
        return alike.first {
            Set($0.grantedEntitlements) == Set(cert.grantedEntitlements) && Set($0.appGroups) == Set(cert.appGroups)
        }
    }

    /// Every other usable pair in the files that would be stored beside the chosen one, best first, so one ZIP
    /// holding several .p12s, or several profiles for one, adds them all. Blocked pairs and older copies of the same
    /// profile are left out.
    static func extras(_ analysis: Analysis, _ ctx: Context, besides chosen: Pair) -> [Pair] {
        var kept = [certificate(chosen, ctx: ctx)]
        return analysis.pairs.map { evaluate($0, ctx) }.sorted(by: better).filter(\.blockers.isEmpty).map(\.pair)
            .filter { pair in
                let cert = certificate(pair, ctx: ctx)
                guard stored(cert, in: kept) == nil else { return false }
                kept.append(cert)
                return true
            }
    }

    /// The line for certificates added alongside the chosen one; it replaces "Also found N other pairs".
    static func alsoAddedNote(_ count: Int) -> CertificateImportNote {
        .init(kind: .alsoAdded, text: "Also added \(count) more \(count == 1 ? "certificate" : "certificates") from these files.")
    }

    static func candidate(_ evaluated: Evaluated, recommended: Bool) -> CertificateCandidate {
        let profile = evaluated.pair.profile.profile
        let info = evaluated.pair.identity.info
        return CertificateCandidate(
            id: evaluated.pair.id, name: displayName(info.commonName), commonName: info.commonName, teamID: profile.teamID,
            teamName: profile.teamName.isEmpty ? displayName(info.commonName) : profile.teamName, kind: evaluated.kind, expires: evaluated.expires,
            deviceCount: profile.provisionsAllDevices ? nil : profile.devices.count, includesThisDevice: evaluated.includes,
            revoked: evaluated.revocation?.revoked, p12File: evaluated.pair.identity.file.shortName,
            profileFile: evaluated.pair.profile.file.shortName, profileName: profile.name, recommended: recommended,
            blocker: evaluated.blockers.first)
    }

    /// "iPhone Distribution: Jane Appleseed (A1B2C3D4E5)" -> "Jane Appleseed".
    static func displayName(_ commonName: String) -> String {
        var name = commonName.replacingOccurrences(of: #"^(Apple|iPhone|iOS) (Distribution|Development|Developer)[^:]*:\s*"#,
                                                   with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s*\([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
        return name.isEmpty ? commonName : name
    }

    static func notes(_ evaluated: Evaluated, _ ctx: Context, others: Int) -> [CertificateImportNote] {
        var result: [CertificateImportNote] = []
        let days = Int(evaluated.expires.timeIntervalSince(ctx.now) / 86_400)
        if days < soonDays {
            result.append(.init(kind: .expiresSoon, text: days <= 0 ? "Expires today." : "Expires in \(days) \(days == 1 ? "day" : "days")."))
        }
        if evaluated.revocation?.revoked == nil {
            result.append(.init(kind: .revocationNotChecked, text: "Apple didn't answer the revocation check. FastSign will try again later."))
        }
        if evaluated.includes == nil {
            result.append(.init(kind: .deviceNotChecked, text: "FastSign can't tell whether this \(deviceName) is in the profile."))
        }
        switch evaluated.pair.identity.source {
        case .file: result.append(.init(kind: .passwordFound, text: "Unlocked with the password in the files."))
        case .common: if !evaluated.pair.identity.password.isEmpty {
            result.append(.init(kind: .passwordFound, text: "Unlocked with a common password."))
        }
        case .link: result.append(.init(kind: .passwordFound, text: "Unlocked with the password in the link."))
        default: break
        }
        if others > 0 {
            result.append(.init(kind: .otherPairs, text: "Also found \(others) other \(others == 1 ? "pair" : "pairs") in the files."))
        }
        return result
    }

    /// Builds the stored Certificate for a pair.
    static func certificate(_ pair: Pair, ctx: Context) -> Certificate {
        let profile = pair.profile.profile
        let info = pair.identity.info
        let revocation = ctx.revocation[info.sha256]
        return Certificate(
            id: info.sha256, name: info.commonName, teamID: profile.teamID,
            teamName: profile.teamName.isEmpty ? displayName(info.commonName) : profile.teamName,
            kind: profile.kind(leafCommonName: info.commonName), applicationIdentifier: profile.applicationIdentifier,
            expires: min(profile.expiration, info.notAfter), deviceCount: profile.devices.count,
            includesThisDevice: ctx.device.includes(profile), grantedEntitlements: profile.entitlements.keys.sorted(),
            appGroups: profile.appGroups, revoked: revocation?.revoked, checkedAt: revocation?.revoked == nil ? nil : ctx.now,
            profileName: profile.name, profileUUID: profile.uuid)
    }
}

// MARK: - Copy (British English, terse, no em dashes, one fix each; never names a seller)

enum Copy {
    struct Detail: Sendable {
        var renewed = false
        var deviceCount = 0
        var platforms: [String] = []
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func problem(_ kind: CertificateImportProblem.Kind, file: String?, date when: Date?, found: CertificateImportFound,
                        canSkip: Bool = false, detail: Detail = .init()) -> CertificateImportProblem {
        let name = file ?? "This file"
        let on = when.map { " on \(date($0))" } ?? ""
        let (title, message, fix): (String, String, String) = switch kind {
        case .needsProfile:
            ("Add the profile", "Got \(name). Now add the .mobileprovision that came with it.", "Choose the .mobileprovision file.")
        case .needsP12:
            ("Add the certificate", "Got \(name). Now add the .p12 that goes with it.", "Choose the .p12 file.")
        case .needsPassword:
            ("Enter the password",
             canSkip ? "\(name) is locked. It may be a better certificate than the one that opened."
                     : "\(name) is locked and no password in the files opened it.",
             "Type the .p12 password.")
        case .wrongPassword:
            ("Wrong password", "That password doesn't open \(name).", "Check it and try again. Passwords are case-sensitive.")
        case .mismatch:
            ("Certificate and profile don't match",
             detail.renewed ? "The profile was made for an older or newer copy of this certificate."
                            : "The profile was made for a different certificate.",
             "Use the profile that came with this certificate.")
        case .deviceNotIncluded:
            ("This certificate isn't for this \(deviceName)",
             "It was made for other devices, so apps signed with it won't install here.",
             "Use a certificate made for this \(deviceName).")
        case .revoked:
            ("Certificate revoked", "Apple revoked this certificate\(on). Apps signed with it won't open.",
             "You'll need a new certificate.")
        case .certificateExpired:
            ("Certificate expired", "This certificate expired\(on).", "You'll need a new certificate.")
        case .profileExpired:
            ("Profile expired", "The profile expired\(on). The certificate itself is still valid.",
             "You'll need a new profile for it.")
        case .notYetValid:
            ("Not valid yet", "This certificate only starts working\(on).",
             "Check the date and time on this \(deviceName), or wait until then.")
        case .appStoreProfile:
            ("App Store profile", "This profile is for uploading to the App Store, so it can't install apps on an \(deviceName).",
             "Use the development or ad hoc profile instead.")
        case .wrongPlatform:
            ("Not an \(deviceName) profile",
             "This profile is for \(detail.platforms.isEmpty ? "another platform" : detail.platforms.joined(separator: ", ")), not iOS.",
             "Use the iOS profile that came with the certificate.")
        case .notACertificate:
            ("No certificate found", "There's no .p12 or .mobileprovision in \(name).",
             "Choose the .zip, or the .p12 and .mobileprovision.")
        case .certificateWithoutKey:
            ("Private key missing", "\(name) has the certificate but not its private key, so it can't sign.",
             "Use the .p12 file instead. A .cer can't sign.")
        case .damagedP12:
            ("Certificate damaged", "\(name) isn't a working .p12.", "Download it again.")
        case .unsupportedP12:
            ("Can't open this .p12", "\(name) uses an encryption FastSign can't read.",
             "Export it again as a .p12.")
        case .damagedProfile:
            ("Profile damaged", "\(name) can't be read.", "Download the .mobileprovision again.")
        case .profileNotFromApple:
            ("Profile not from Apple", "\(name) isn't signed by Apple, so iOS won't accept it.",
             "Use the original .mobileprovision file.")
        case .encryptedZip:
            ("ZIP has a password", "\(name) is locked with its own password.", "Unzip it in Files first, then add what's inside.")
        case .damagedZip:
            ("Can't open the ZIP", "\(name) is damaged or incomplete.", "Download it again.")
        case .tooLarge:
            ("File too large", "\(name) is too big to be a certificate.", "Choose the certificate .zip, or the .p12 and .mobileprovision.")
        case .unreadableFile:
            ("Can't read the file", "\(name) couldn't be read.", "Choose it again.")
        case .linkExpired:
            ("Link expired", "This certificate link has expired. Links last 24 hours.", "Ask for a new link, or add the files instead.")
        case .linkInvalid:
            ("Link not recognised", "This link doesn't contain a certificate.", "Ask for a new link, or add the files instead.")
        case .linkUnreachable:
            ("Couldn't open the link", "FastSign couldn't download the certificate.", "Check your connection and try again.")
        case .couldNotSave:
            ("Couldn't save", "The certificate couldn't be saved on this \(deviceName).", "Try again. If it keeps failing, restart FastSign.")
        }
        return CertificateImportProblem(kind: kind, title: title, message: message, fix: fix, file: file, date: when,
                                        found: found, canSkip: canSkip)
    }
}

// MARK: - In-memory ZIP (wanted entries only, never written to disk by path)

enum ZipFile {
    struct Entry { var name: String; var data: Data }

    static func looksLikeZip(_ data: Data) -> Bool {
        data.count >= 22 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4b &&
            ((data[data.startIndex + 2] == 3 && data[data.startIndex + 3] == 4) || (data[data.startIndex + 2] == 5 && data[data.startIndex + 3] == 6))
    }

    private struct Central {
        var name: String
        var flags: UInt16
        var method: UInt16
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localHeader: Int
        var mode: UInt32
    }

    private static func centralDirectory(_ data: Data) -> [Central]? {
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        func u32(_ offset: Int) -> Int { u16(offset) | u16(offset + 2) << 16 }
        guard bytes.count >= 22 else { return nil }
        var end = bytes.count - 22
        let stop = max(0, bytes.count - 22 - 65_535)
        while end >= stop {
            if bytes[end] == 0x50, bytes[end + 1] == 0x4b, bytes[end + 2] == 5, bytes[end + 3] == 6 { break }
            end -= 1
        }
        guard end >= stop else { return nil }
        let count = u16(end + 10)
        var at = u32(end + 16)
        var entries: [Central] = []
        for _ in 0..<count {
            guard at + 46 <= bytes.count, u32(at) == 0x02014b50 else { return entries.isEmpty && count > 0 ? nil : entries }
            let flags = UInt16(u16(at + 8)), method = UInt16(u16(at + 10))
            let crc = UInt32(u32(at + 16)), compressedSize = u32(at + 20), size = u32(at + 24)
            let nameLength = u16(at + 28), extraLength = u16(at + 30), commentLength = u16(at + 32)
            let attributes = UInt32(truncatingIfNeeded: u32(at + 38)), localHeader = u32(at + 42)
            guard at + 46 + nameLength <= bytes.count else { return nil }
            let raw = Data(bytes[(at + 46)..<(at + 46 + nameLength)])
            let name = (flags & 0x800) != 0 ? String(decoding: raw, as: UTF8.self)
                : (String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? "")
            entries.append(Central(name: name.replacingOccurrences(of: "\\", with: "/"), flags: flags, method: method, crc: crc,
                                   compressedSize: compressedSize, size: size, localHeader: localHeader, mode: attributes >> 16))
            at += 46 + nameLength + extraLength + commentLength
            if entries.count > CertificateIntake.maxZipEntries { break }
        }
        return entries
    }

    static func names(_ data: Data) -> [String] { centralDirectory(data)?.map(\.name) ?? [] }

    /// Reads the entries `want` asks for (want returns a byte cap, 0 = skip).
    static func read(_ data: Data, want: (String, Int) -> Int, budget: inout Int) -> Result<[Entry], ZipError> {
        guard let dir = centralDirectory(data) else { return .failure(.damagedZip) }
        if dir.count > CertificateIntake.maxZipEntries { return .failure(.tooLarge) }
        let base = data.startIndex
        var entries: [Entry] = []
        for entry in dir {
            if entry.name.hasSuffix("/") || (entry.mode & 0o170000) == 0o120000 { continue }   // folders, symlinks
            if entry.name.split(separator: "/").contains("..") || entry.name.hasPrefix("/") { continue }
            let cap = want(entry.name, entry.size)
            if cap <= 0 { continue }
            if entry.flags & 1 != 0 { return .failure(.encryptedZip) }
            if entry.size > cap || entry.size == 0xFFFF_FFFF || entry.compressedSize == 0xFFFF_FFFF { continue }
            budget -= entry.size
            if budget < 0 { return .failure(.tooLarge) }
            guard entry.localHeader + 30 <= data.count else { return .failure(.damagedZip) }
            let header = data.subdata(in: (base + entry.localHeader)..<(base + entry.localHeader + 30))
            guard header[0] == 0x50, header[1] == 0x4b, header[2] == 3, header[3] == 4 else { return .failure(.damagedZip) }
            let start = entry.localHeader + 30 + (Int(header[26]) | Int(header[27]) << 8) + (Int(header[28]) | Int(header[29]) << 8)
            guard start + entry.compressedSize <= data.count else { return .failure(.damagedZip) }
            let raw = data.subdata(in: (base + start)..<(base + start + entry.compressedSize))
            let content: Data?
            switch entry.method {
            case 0: content = raw
            case 8: content = CertCrypto.inflate(raw, size: entry.size)
            default: content = nil                                     // bzip2, deflate64...: skip
            }
            guard let content else { if entry.method == 0 || entry.method == 8 { return .failure(.damagedZip) }; continue }
            guard CertCrypto.crc32(content) == entry.crc else { return .failure(.damagedZip) }
            entries.append(Entry(name: entry.name, data: content))
        }
        return .success(entries)
    }

    typealias ZipError = CertificateImportProblem.Kind
}

extension CertificateImportProblem.Kind: Error {}

// MARK: - Links

enum CertificateLink: Sendable, Equatable {
    /// fastsign://import-certificate or feather://import-certificate, ?p12=<b64>&mobileprovision=<b64>&password=<b64>
    /// (Feather's parameters). Everything is in the link itself: nothing is fetched.
    case inline(p12: Data, profile: Data, password: String)

    /// The schemes whose import-certificate links are read. Only fastsign is claimed in Info.plist; feather links
    /// arrive by paste.
    static let schemes: Set<String> = ["fastsign", "feather"]

    /// Longest link read: the largest .p12 and profile the intake accepts, in base64, plus room for the rest.
    static let maxLinkBytes = (CertificateIntake.maxIdentityBytes + CertificateIntake.maxProfileBytes) / 3 * 4 + 8_192

    static func parse(_ url: URL) -> CertificateLink? {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme), url.host?.lowercased() == "import-certificate",
              url.absoluteString.utf8.count <= maxLinkBytes,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> Data? {
            guard let raw = items.first(where: { $0.name == name })?.value else { return nil }
            return base64(raw.removingPercentEncoding ?? raw)
        }
        guard let p12 = value("p12"), let profile = value("mobileprovision") else { return nil }
        let password = value("password").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return .inline(p12: p12, profile: profile, password: password)
    }

    private static func base64(_ string: String) -> Data? {
        var padded = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: " ", with: "+")
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded)
    }
}
