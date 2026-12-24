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

enum CertificateIntake {
    // MARK: - Limits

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

    /// Tried after typed and found passwords.
    static let commonPasswords: [String] = {
        var list = ["", "1", "2", "123", "1234", "12345", "123456", "12345678", "111111", "0000", "password"]
        #if OFFICIAL_BUILD
        list += KnownPasswords.all
        #endif
        return list
    }()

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
        if CertificateZip.looksLikeZip(data) {
            inputs.sawArchive = true
            guard depth < maxZipDepth else { return }
            switch CertificateZip.read(data, want: { name, size in wantedSize(name: name, size: size) }, budget: &budget) {
            case .failure(let kind): inputs.problems[kind] = inputs.problems[kind] ?? file.shortName
            case .success(let entries):
                for entry in entries {
                    add(IntakeFile(path: file.path + "/" + entry.name, data: entry.data), depth: depth + 1, into: &inputs,
                        budget: &budget)
                }
                // Names of entries we didn't read can still carry the password ("password 1234/").
                for name in CertificateZip.names(data) where !isJunk(name) {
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

    /// dist, adhoc, release, prod +1; dev, debug -1.
    static func nameHint(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.range(of: #"dist|ad[-_ ]?hoc|release|prod"#, options: .regularExpression) != nil { return 1 }
        if lower.range(of: #"dev|debug"#, options: .regularExpression) != nil { return -1 }
        return 0
    }
}

extension CertificateImportProblem.Kind: Error {}
