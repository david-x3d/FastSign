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

/// D18: "iPad" or "iPhone" for this file's copy (Views' Device.name isn't built into tools/cert-linux). From the
/// hardware model, so it's right off the main actor too; anything else (a Linux test host) reads as iPhone.
private let deviceName: String = {
    var u = utsname()
    uname(&u)
    let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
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

    // MARK: Gather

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
        for f in files { add(f, depth: 0, into: &inputs, budget: &budget) }
        return inputs
    }

    static func isJunk(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.contains(where: { $0 == "__MACOSX" }) { return true }
        guard let name = parts.last else { return true }
        return name.hasPrefix("._") || name == ".DS_Store" || name == "Thumbs.db" || name == "desktop.ini"
    }

    private static func add(_ f: IntakeFile, depth: Int, into inputs: inout Inputs, budget: inout Int) {
        if isJunk(f.path) { return }
        inputs.seen.append(f.shortName)
        inputs.nameHints += passwordHints(fromPath: f.path)
        let d = f.data
        if ZipFile.looksLikeZip(d) {
            inputs.sawArchive = true
            guard depth < maxZipDepth else { return }
            switch ZipFile.read(d, want: { name, size in wantedSize(name: name, size: size) }, budget: &budget) {
            case .failure(let kind): inputs.problems[kind] = inputs.problems[kind] ?? f.shortName
            case .success(let entries):
                for e in entries {
                    add(IntakeFile(path: f.path + "/" + e.name, data: e.data), depth: depth + 1, into: &inputs,
                        budget: &budget)
                }
                // Names of entries we didn't read can still carry the password ("password 1234/").
                for name in ZipFile.names(d) where !isJunk(name) {
                    inputs.nameHints += passwordHints(fromPath: name)
                }
            }
            return
        }
        let ext = f.ext
        if CertCrypto.isPKCS12(d) || ext == "p12" || ext == "pfx" {
            if inputs.identities.count < maxIdentities, d.count <= maxIdentityBytes { inputs.identities.append(f) }
            else if d.count > maxIdentityBytes { inputs.problems[.tooLarge] = f.shortName }
            return
        }
        if looksLikeProfile(d) || ext == "mobileprovision" || ext == "provisionprofile" {
            if inputs.profiles.count < maxProfiles, d.count <= maxProfileBytes { inputs.profiles.append(f) }
            else if d.count > maxProfileBytes { inputs.problems[.tooLarge] = f.shortName }
            return
        }
        if CertCrypto.isX509(d) {
            inputs.bareCertificates.append(f)
            return
        }
        if d.count <= maxTextBytes, let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) {
            if text.contains("-----BEGIN ") && (text.contains("PRIVATE KEY-----") || text.contains("CERTIFICATE-----")) {
                if inputs.identities.count < maxIdentities { inputs.identities.append(f) }
                return
            }
            if looksLikeBase64(text) && d.count >= 1024 {
                // A .p12 pasted as base64. fs_identity_open decodes it; anything else fails as "not a certificate".
                if inputs.identities.count < maxIdentities { inputs.identities.append(f) }
                return
            }
            if d.count <= maxNoteBytes, ["txt", "text", "md", "rtf", ""].contains(ext) || f.fileName.lowercased().contains("pass") {
                inputs.notes.append(text)
                // A note named like the password ("1234.txt") is worth one try.
                let base = (f.fileName as NSString).deletingPathExtension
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

    // MARK: Passwords

    /// The bot's note parser: per line (first 12), the text after a label (":", "=", "："), the whole line when it
    /// has no spaces, and the last word. Plus the first word after a label and quotes stripped.
    static func passwordsFromNotes(_ notes: [String]) -> [String] {
        var found: [String] = []
        for note in notes {
            let lines = note.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(12)
            for line in lines {
                if let r = line.range(of: #"[:：=]\s*(\S.*)$"#, options: .regularExpression) {
                    var after = String(line[r]).dropFirst().trimmingCharacters(in: .whitespaces)
                    if after.hasPrefix(":") || after.hasPrefix("=") { after = String(after.dropFirst()).trimmingCharacters(in: .whitespaces) }
                    found.append(after)
                    if let first = after.split(separator: " ").first { found.append(String(first)) }
                }
                if !line.contains(where: \.isWhitespace) { found.append(line) }
                if let last = line.split(whereSeparator: \.isWhitespace).last { found.append(String(last)) }
            }
        }
        var out: [String] = []
        for p in found {
            out.append(p)
            let stripped = p.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`“”‘’<>[]()"))
            if stripped != p { out.append(stripped) }
        }
        return out.filter { !$0.isEmpty && $0.count <= 64 }
    }

    /// "Password 1234/", "pass-abc.txt", "mk 1", "密码：1": passwords in names.
    static func passwordHints(fromPath path: String) -> [String] {
        let pattern = #"(?i)(?:password|passwd|pass|pwd|pw|mật khẩu|mat khau|mk|密码|密碼)\s*[-_:=：#]?\s*([^\s/\\]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [String] = []
        let ns = path as NSString
        for m in re.matches(in: path, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
            var v = ns.substring(with: m.range(at: 1))
            for ext in [".txt", ".p12", ".pfx", ".zip", ".mobileprovision", ".text"] where v.lowercased().hasSuffix(ext) {
                v = String(v.dropLast(ext.count))
            }
            v = v.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;"))
            if !v.isEmpty, v.count <= 64, !["word", "word.txt", "txt"].contains(v.lowercased()) { out.append(v) }
        }
        return out
    }

    // MARK: Analyse (unlock every .p12, read every profile, pair them)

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
        var a = Analysis(inputs: inputs)
        a.typed = typed

        // Password ladder: typed, from links, from notes and names, then common ones.
        var ladder: [(String, CertificateImportFound.PasswordSource)] = []
        var seen = Set<String>()
        func push(_ p: String, _ s: CertificateImportFound.PasswordSource) {
            guard ladder.count < maxPasswords, seen.insert(p).inserted else { return }
            ladder.append((p, s))
        }
        if let typed { push(typed, .typed) }
        inputs.linkPasswords.forEach { push($0, .link) }
        passwordsFromNotes(inputs.notes).forEach { push($0, .file) }
        inputs.nameHints.forEach { push($0, .file) }
        commonPasswords.forEach { push($0, .common) }

        // Likeliest first (dist/ before dev/), so a refusal names the file a person expects.
        let candidates = inputs.identities.sorted { nameHint($0.path) > nameHint($1.path) }
        for f in candidates {
            var outcome: CertificateImportProblem.Kind? = .needsPassword
            for (pw, source) in ladder {
                switch CertCrypto.open(f.data, password: pw, exportPassword: exportPassword) {
                case .opened(let o):
                    if let info = ZS.certInfo(o.leafDER) {
                        a.opened.append(Identity(file: f, password: pw, source: source, leafDER: o.leafDER,
                                                 issuerDER: o.issuerDER ?? info.issuerDER, p12: o.p12, spki: o.spkiSHA256,
                                                 info: info))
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
            if outcome == .needsPassword { a.locked.append(f) }
            else if let outcome { a.unusable.append((f, outcome)) }
        }

        for f in inputs.profiles {
            guard let p = try? ProvisioningProfile(data: f.data) else {
                a.badProfiles.append((f, .damagedProfile))
                continue
            }
            let signed = CertCrypto.appleSigned(f.data, extraRootPEM: trustRootPEM)
            a.profiles.append(ReadProfile(file: f, profile: p, appleSigned: signed, certDERs: Set(p.developerCertificates),
                                          certSPKIs: Set(p.developerCertificates.compactMap(CertCrypto.spkiSHA256))))
        }
        // Same UUID twice (the profile at the top and again in a folder): keep one.
        var uuids = Set<String>()
        a.profiles = a.profiles.filter { $0.profile.uuid.isEmpty || uuids.insert($0.profile.uuid).inserted }

        // The same certificate in two files (cert.p12 and dist/cert.p12): keep one.
        var leaves = Set<String>()
        a.opened = a.opened.filter { leaves.insert($0.info.sha256).inserted }

        for i in a.opened {
            for p in a.profiles {
                if p.certDERs.contains(i.leafDER) { a.pairs.append(Pair(identity: i, profile: p)) }
                else if p.certSPKIs.contains(i.spki) { a.sameKeyOnly = true }
            }
        }
        return a
    }

    static func nameHint(_ name: String) -> Int {
        let l = name.lowercased()
        if l.range(of: #"dist|ad[-_ ]?hoc|release|prod"#, options: .regularExpression) != nil { return 1 }
        if l.range(of: #"dev|debug"#, options: .regularExpression) != nil { return -1 }
        return 0
    }

    // MARK: Decide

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
        let p = pair.profile.profile
        let info = pair.identity.info
        let rev = ctx.revocation[info.sha256]
        let includes = ctx.device.includes(p)
        let kind = p.kind(leafCommonName: info.commonName)
        var blockers: [CertificateImportProblem.Kind] = []
        let appStore = !p.provisionsAllDevices && p.devices.isEmpty
        if appStore { blockers.append(.appStoreProfile) }
        if !p.isForIOS { blockers.append(.wrongPlatform) }
        if !pair.profile.appleSigned { blockers.append(.profileNotFromApple) }
        if rev?.revoked == true { blockers.append(.revoked) }
        if info.notAfter <= ctx.now { blockers.append(.certificateExpired) }
        else if p.expiration <= ctx.now { blockers.append(.profileExpired) }
        if info.notBefore > ctx.now.addingTimeInterval(300) { blockers.append(.notYetValid) }
        if includes == false && !appStore { blockers.append(.deviceNotIncluded) }

        let usable = !(appStore || !p.isForIOS || !pair.profile.appleSigned)
        let live = !blockers.contains(where: { [.certificateExpired, .profileExpired, .notYetValid].contains($0) })
        let notRevoked = rev?.revoked != true
        let device: Double = includes == true ? 2 : (includes == nil ? 1 : 0)
        let notDev: Double = (p.getTaskAllow && !p.provisionsAllDevices) ? 0 : 1
        let hint = Double(nameHint(pair.profile.file.path) + nameHint(pair.identity.file.path))
        let expires = min(p.expiration, info.notAfter)
        return Evaluated(pair: pair, blockers: blockers, includes: includes, revocation: rev, expires: expires, kind: kind,
                         rank: [usable ? 1 : 0, live ? 1 : 0, notRevoked ? 1 : 0, device, notDev, hint,
                                expires.timeIntervalSince1970])
    }

    static func better(_ a: Evaluated, _ b: Evaluated) -> Bool {
        for (x, y) in zip(a.rank, b.rank) where x != y { return x > y }
        return a.pair.id < b.pair.id
    }

    static func decide(_ a: Analysis, _ ctx: Context, choice: String? = nil, skipLocked: Bool = false) -> Decision {
        var found = CertificateImportFound(
            p12: (a.opened.first?.file ?? a.locked.first ?? a.inputs.identities.first)?.shortName,
            profile: (a.profiles.first?.file ?? a.inputs.profiles.first)?.shortName,
            password: a.opened.first.map { $0.source },
            p12Count: a.inputs.identities.count, profileCount: a.inputs.profiles.count)

        func problem(_ k: CertificateImportProblem.Kind, file: String? = nil, date: Date? = nil, canSkip: Bool = false,
                     detail: Copy.Detail = .init(), candidate: CertificateCandidate? = nil) -> Decision {
            var p = Copy.problem(k, file: file, date: date, found: found, canSkip: canSkip, detail: detail)
            p.candidate = candidate
            return .problem(p)
        }
        func askPassword(canSkip: Bool, fallback: CertificateCandidate? = nil) -> Decision {
            found.password = nil
            found.p12 = a.locked.first?.shortName ?? found.p12
            return problem(a.typed == nil ? .needsPassword : .wrongPassword, file: found.p12, canSkip: canSkip, candidate: fallback)
        }
        func ownProblem() -> Decision {
            // The .p12 candidates that aren't usable, worst news first.
            for k in [CertificateImportProblem.Kind.unsupportedP12, .damagedP12, .certificateWithoutKey, .notACertificate] {
                if let (f, _) = a.unusable.first(where: { $0.1 == k }) {
                    let kind: CertificateImportProblem.Kind = (k == .notACertificate && ["p12", "pfx"].contains(f.ext)) ? .damagedP12 : k
                    found.p12 = f.shortName
                    return problem(kind, file: f.shortName)
                }
            }
            return problem(.notACertificate, file: a.inputs.seen.first)
        }

        // Nothing paired: say exactly what's missing or wrong.
        if a.pairs.isEmpty {
            let fileProblem = [CertificateImportProblem.Kind.encryptedZip, .damagedZip, .tooLarge, .unreadableFile]
                .first { a.inputs.problems[$0] != nil }
            if a.inputs.identities.isEmpty && a.inputs.profiles.isEmpty {
                if let k = fileProblem { return problem(k, file: a.inputs.problems[k]) }
                if let cer = a.inputs.bareCertificates.first { return problem(.certificateWithoutKey, file: cer.shortName) }
                return problem(.notACertificate, file: a.inputs.seen.first)
            }
            if a.inputs.profiles.isEmpty {
                if a.opened.isEmpty && a.locked.isEmpty { return ownProblem() }
                return problem(.needsProfile, file: found.p12)
            }
            if a.inputs.identities.isEmpty {
                if let k = fileProblem { return problem(k, file: a.inputs.problems[k]) }
                if let cer = a.inputs.bareCertificates.first { return problem(.certificateWithoutKey, file: cer.shortName) }
                if a.profiles.isEmpty, let (f, k) = a.badProfiles.first { return problem(k, file: f.shortName) }
                return problem(.needsP12, file: found.profile)
            }
            if a.opened.isEmpty {
                if !a.locked.isEmpty { return askPassword(canSkip: false) }
                return ownProblem()
            }
            if a.profiles.isEmpty, let (f, k) = a.badProfiles.first {
                found.profile = f.shortName
                return problem(k, file: f.shortName)
            }
            if !a.locked.isEmpty { return askPassword(canSkip: false) }
            return problem(.mismatch, file: found.profile, detail: .init(renewed: a.sameKeyOnly))
        }

        let all = a.pairs.map { evaluate($0, ctx) }.sorted(by: better)
        let viable = all.filter { $0.blockers.isEmpty }

        func candidates(_ list: [Evaluated], recommended: String?) -> [CertificateCandidate] {
            list.map { candidate($0, recommended: $0.pair.id == recommended) }
        }
        func ready(_ e: Evaluated) -> Decision {
            found.p12 = e.pair.identity.file.shortName
            found.profile = e.pair.profile.file.shortName
            found.password = e.pair.identity.source
            let others = all.filter { $0.pair.id != e.pair.id }
            return .ready(e.pair, found, notes: notes(e, ctx, others: others.count),
                          alternatives: candidates(others, recommended: nil))
        }
        func blocked(_ e: Evaluated) -> Decision {
            found.p12 = e.pair.identity.file.shortName
            found.profile = e.pair.profile.file.shortName
            found.password = e.pair.identity.source
            let k = e.blockers[0]
            let date: Date? = switch k {
            case .revoked: e.revocation?.revokedAt
            case .certificateExpired: e.pair.identity.info.notAfter
            case .profileExpired: e.pair.profile.profile.expiration
            case .notYetValid: e.pair.identity.info.notBefore
            default: nil
            }
            let file = [.profileExpired, .appStoreProfile, .wrongPlatform, .profileNotFromApple, .deviceNotIncluded]
                .contains(k) ? found.profile : found.p12
            return problem(k, file: file, date: date,
                           detail: .init(deviceCount: e.pair.profile.profile.devices.count,
                                         platforms: e.pair.profile.profile.platforms),
                           candidate: candidate(e, recommended: false))
        }

        if let choice, let picked = all.first(where: { $0.pair.id == choice }) {
            return picked.blockers.isEmpty ? ready(picked) : blocked(picked)
        }

        // A locked .p12 may be the better certificate: a distribution profile nobody matched yet (bot rule), or
        // nothing usable without it.
        if !a.locked.isEmpty && !skipLocked {
            let matched = Set(a.pairs.map { ObjectIdentifier($0.profile.profile.plist as AnyObject) })
            _ = matched
            let pairedUUIDs = Set(a.pairs.map { $0.profile.profile.uuid })
            let unmatched = a.profiles.filter { !pairedUUIDs.contains($0.profile.uuid) && $0.profile.isForIOS &&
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
            let distinct = viable.reduce(into: [Evaluated]()) { acc, e in
                if !acc.contains(where: { $0.pair.identity.info.sha256 == e.pair.identity.info.sha256 }) { acc.append(e) }
            }
            found.password = best.pair.identity.source
            return .choose(candidates(distinct, recommended: best.pair.id), found)
        }
        return ready(best)
    }

    static func candidate(_ e: Evaluated, recommended: Bool) -> CertificateCandidate {
        let p = e.pair.profile.profile
        let info = e.pair.identity.info
        return CertificateCandidate(
            id: e.pair.id, name: displayName(info.commonName), commonName: info.commonName, teamID: p.teamID,
            teamName: p.teamName.isEmpty ? displayName(info.commonName) : p.teamName, kind: e.kind, expires: e.expires,
            deviceCount: p.provisionsAllDevices ? nil : p.devices.count, includesThisDevice: e.includes,
            revoked: e.revocation?.revoked, p12File: e.pair.identity.file.shortName,
            profileFile: e.pair.profile.file.shortName, profileName: p.name, recommended: recommended,
            blocker: e.blockers.first)
    }

    /// "iPhone Distribution: Amber Genry (V2T5CJNXU7)" -> "Amber Genry".
    static func displayName(_ cn: String) -> String {
        var s = cn.replacingOccurrences(of: #"^(Apple|iPhone|iOS) (Distribution|Development|Developer)[^:]*:\s*"#,
                                        with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
        return s.isEmpty ? cn : s
    }

    static func notes(_ e: Evaluated, _ ctx: Context, others: Int) -> [CertificateImportNote] {
        var out: [CertificateImportNote] = []
        let days = Int(e.expires.timeIntervalSince(ctx.now) / 86_400)
        if days < soonDays {
            out.append(.init(kind: .expiresSoon, text: days <= 0 ? "Expires today." : "Expires in \(days) \(days == 1 ? "day" : "days")."))
        }
        if e.revocation?.revoked == nil {
            out.append(.init(kind: .revocationNotChecked, text: "Apple didn't answer the revocation check. FastSign will try again later."))
        }
        if e.includes == nil {
            out.append(.init(kind: .deviceNotChecked, text: "FastSign can't tell whether this \(deviceName) is in the profile."))
        }
        if let bid = e.pair.profile.profile.explicitBundleID {
            out.append(.init(kind: .singleAppProfile,
                             text: "This profile is for one app ID (\(bid)), so apps signed with it share one identity. Links and file pickers may open the wrong app."))
        }
        switch e.pair.identity.source {
        case .file: out.append(.init(kind: .passwordFound, text: "Unlocked with the password in the files."))
        case .common: if !e.pair.identity.password.isEmpty {
            out.append(.init(kind: .passwordFound, text: "Unlocked with a common password."))
        }
        case .link: out.append(.init(kind: .passwordFound, text: "Unlocked with the password in the link."))
        default: break
        }
        if others > 0 {
            out.append(.init(kind: .otherPairs, text: "Also found \(others) other \(others == 1 ? "pair" : "pairs") in the files."))
        }
        return out
    }

    /// Builds the stored Certificate for a pair.
    static func certificate(_ pair: Pair, ctx: Context) -> Certificate {
        let p = pair.profile.profile
        let info = pair.identity.info
        let rev = ctx.revocation[info.sha256]
        return Certificate(
            id: info.sha256, name: info.commonName, teamID: p.teamID,
            teamName: p.teamName.isEmpty ? displayName(info.commonName) : p.teamName,
            kind: p.kind(leafCommonName: info.commonName), applicationIdentifier: p.applicationIdentifier,
            expires: min(p.expiration, info.notAfter), deviceCount: p.devices.count,
            includesThisDevice: ctx.device.includes(p), grantedEntitlements: p.entitlements.keys.sorted(),
            appGroups: p.appGroups, revoked: rev?.revoked, checkedAt: rev?.revoked == nil ? nil : ctx.now,
            profileName: p.name, profileUUID: p.uuid)
    }
}

// MARK: - Copy (British English, terse, no em dashes, one fix each; never names a seller)

enum Copy {
    struct Detail: Sendable {
        var renewed = false
        var deviceCount = 0
        var platforms: [String] = []
    }

    static func date(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "d MMM yyyy"
        return f.string(from: d)
    }

    static func problem(_ k: CertificateImportProblem.Kind, file: String?, date d: Date?, found: CertificateImportFound,
                        canSkip: Bool = false, detail: Detail = .init()) -> CertificateImportProblem {
        let f = file ?? "This file"
        let on = d.map { " on \(date($0))" } ?? ""
        let (title, message, fix): (String, String, String) = switch k {
        case .needsProfile:
            ("Add the profile", "Got \(f). Now add the .mobileprovision that came with it.", "Choose the .mobileprovision file.")
        case .needsP12:
            ("Add the certificate", "Got \(f). Now add the .p12 that goes with it.", "Choose the .p12 file.")
        case .needsPassword:
            ("Enter the password",
             canSkip ? "\(f) is locked. It may be a better certificate than the one that opened."
                     : "\(f) is locked and no password in the files opened it.",
             "Type the .p12 password from your seller.")
        case .wrongPassword:
            ("Wrong password", "That password doesn't open \(f).", "Check it and try again. Passwords are case-sensitive.")
        case .mismatch:
            ("Certificate and profile don't match",
             detail.renewed ? "The profile was made for an older or newer copy of this certificate."
                            : "The profile was made for a different certificate.",
             "Ask your seller for the matching profile.")
        case .deviceNotIncluded:
            ("This \(deviceName) isn't in the profile",
             "The profile lists \(detail.deviceCount) \(detail.deviceCount == 1 ? "device" : "devices"), and this \(deviceName) isn't one of them. iOS would refuse every app signed with it.",
             "Ask your seller to add this \(deviceName) and send a new profile.")
        case .revoked:
            ("Certificate revoked", "Apple revoked this certificate\(on). Apps signed with it won't open.",
             "Get a new certificate from your seller.")
        case .certificateExpired:
            ("Certificate expired", "This certificate expired\(on).", "Get a new certificate from your seller.")
        case .profileExpired:
            ("Profile expired", "The profile expired\(on). The certificate itself is still valid.",
             "Ask your seller for a new profile.")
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
            ("No certificate found", "There's no .p12 or .mobileprovision in \(f).",
             "Choose the .zip, or the .p12 and .mobileprovision, from your seller.")
        case .certificateWithoutKey:
            ("Private key missing", "\(f) has the certificate but not its private key, so it can't sign.",
             "Use the .p12 file instead. If you only have a .cer, ask your seller for the .p12.")
        case .damagedP12:
            ("Certificate damaged", "\(f) isn't a working .p12.", "Download it again, or ask your seller for a new copy.")
        case .unsupportedP12:
            ("Can't open this .p12", "\(f) uses an encryption FastSign can't read.",
             "Export it again as .p12, or ask your seller for a new copy.")
        case .damagedProfile:
            ("Profile damaged", "\(f) can't be read.", "Download the .mobileprovision again.")
        case .profileNotFromApple:
            ("Profile not from Apple", "\(f) isn't signed by Apple, so iOS won't accept it.",
             "Use the original .mobileprovision file.")
        case .encryptedZip:
            ("ZIP has a password", "\(f) is locked with its own password.", "Unzip it in Files first, then add what's inside.")
        case .damagedZip:
            ("Can't open the ZIP", "\(f) is damaged or incomplete.", "Download it again.")
        case .tooLarge:
            ("File too large", "\(f) is too big to be a certificate.", "Choose the certificate .zip, or the .p12 and .mobileprovision.")
        case .unreadableFile:
            ("Can't read the file", "\(f) couldn't be read.", "Choose it again.")
        case .linkExpired:
            ("Link expired", "This certificate link has expired. Links last 24 hours.", "Ask for a new link, or add the files instead.")
        case .linkInvalid:
            ("Link not recognised", "This link doesn't contain a certificate.", "Ask for a new link, or add the files instead.")
        case .linkUnreachable:
            ("Couldn't open the link", "FastSign couldn't download the certificate.", "Check your connection and try again.")
        case .couldNotSave:
            ("Couldn't save", "The certificate couldn't be saved on this \(deviceName).", "Try again. If it keeps failing, restart FastSign.")
        }
        return CertificateImportProblem(kind: k, title: title, message: message, fix: fix, file: file, date: d,
                                        found: found, canSkip: canSkip)
    }
}

// MARK: - In-memory ZIP (wanted entries only, never written to disk by path)

enum ZipFile {
    struct Entry { var name: String; var data: Data }

    static func looksLikeZip(_ d: Data) -> Bool {
        d.count >= 22 && d[d.startIndex] == 0x50 && d[d.startIndex + 1] == 0x4b &&
            ((d[d.startIndex + 2] == 3 && d[d.startIndex + 3] == 4) || (d[d.startIndex + 2] == 5 && d[d.startIndex + 3] == 6))
    }

    private struct Central { var name: String; var flags: UInt16; var method: UInt16; var crc: UInt32
        var csize: Int; var size: Int; var local: Int; var mode: UInt32 }

    private static func centralDirectory(_ d: Data) -> [Central]? {
        let b = [UInt8](d)
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        guard b.count >= 22 else { return nil }
        var e = b.count - 22
        let stop = max(0, b.count - 22 - 65_535)
        while e >= stop {
            if b[e] == 0x50, b[e + 1] == 0x4b, b[e + 2] == 5, b[e + 3] == 6 { break }
            e -= 1
        }
        guard e >= stop else { return nil }
        let count = u16(e + 10)
        var p = u32(e + 16)
        var out: [Central] = []
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x02014b50 else { return out.isEmpty && count > 0 ? nil : out }
            let flags = UInt16(u16(p + 8)), method = UInt16(u16(p + 10))
            let crc = UInt32(u32(p + 16)), csize = u32(p + 20), size = u32(p + 24)
            let nl = u16(p + 28), xl = u16(p + 30), cl = u16(p + 32)
            let attrs = UInt32(truncatingIfNeeded: u32(p + 38)), local = u32(p + 42)
            guard p + 46 + nl <= b.count else { return nil }
            let raw = Data(b[(p + 46)..<(p + 46 + nl)])
            let name = (flags & 0x800) != 0 ? String(decoding: raw, as: UTF8.self)
                : (String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? "")
            out.append(Central(name: name.replacingOccurrences(of: "\\", with: "/"), flags: flags, method: method, crc: crc,
                               csize: csize, size: size, local: local, mode: attrs >> 16))
            p += 46 + nl + xl + cl
            if out.count > CertificateIntake.maxZipEntries { break }
        }
        return out
    }

    static func names(_ d: Data) -> [String] { centralDirectory(d)?.map(\.name) ?? [] }

    /// Reads the entries `want` asks for (want returns a byte cap, 0 = skip).
    static func read(_ d: Data, want: (String, Int) -> Int, budget: inout Int) -> Result<[Entry], ZipError> {
        guard let dir = centralDirectory(d) else { return .failure(.damagedZip) }
        if dir.count > CertificateIntake.maxZipEntries { return .failure(.tooLarge) }
        let b = d.startIndex
        var out: [Entry] = []
        for c in dir {
            if c.name.hasSuffix("/") || (c.mode & 0o170000) == 0o120000 { continue }   // folders, symlinks
            if c.name.split(separator: "/").contains("..") || c.name.hasPrefix("/") { continue }
            let cap = want(c.name, c.size)
            if cap <= 0 { continue }
            if c.flags & 1 != 0 { return .failure(.encryptedZip) }
            if c.size > cap || c.size == 0xFFFF_FFFF || c.csize == 0xFFFF_FFFF { continue }
            budget -= c.size
            if budget < 0 { return .failure(.tooLarge) }
            guard c.local + 30 <= d.count else { return .failure(.damagedZip) }
            let h = d.subdata(in: (b + c.local)..<(b + c.local + 30))
            guard h[0] == 0x50, h[1] == 0x4b, h[2] == 3, h[3] == 4 else { return .failure(.damagedZip) }
            let start = c.local + 30 + (Int(h[26]) | Int(h[27]) << 8) + (Int(h[28]) | Int(h[29]) << 8)
            guard start + c.csize <= d.count else { return .failure(.damagedZip) }
            let raw = d.subdata(in: (b + start)..<(b + start + c.csize))
            let data: Data?
            switch c.method {
            case 0: data = raw
            case 8: data = CertCrypto.inflate(raw, size: c.size)
            default: data = nil                                     // bzip2, deflate64...: skip
            }
            guard let data else { if c.method == 0 || c.method == 8 { return .failure(.damagedZip) }; continue }
            guard CertCrypto.crc32(data) == c.crc else { return .failure(.damagedZip) }
            out.append(Entry(name: c.name, data: data))
        }
        return .success(out)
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
        func value(_ n: String) -> Data? {
            guard let v = items.first(where: { $0.name == n })?.value else { return nil }
            return base64(v.removingPercentEncoding ?? v)
        }
        guard let p12 = value("p12"), let profile = value("mobileprovision") else { return nil }
        let password = value("password").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return .inline(p12: p12, profile: profile, password: password)
    }

    private static func base64(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: " ", with: "+")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
}
