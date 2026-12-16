import Foundation

/// FastSign updating itself (E11, docs/SELF-UPDATE.md): a newer FastSign IPA is signed with the user's certificate
/// and installed over the running copy, keeping its bundle ID, team, keychain and App Groups so the data stays.
///
/// Everything here is pure (Foundation only) so tools/engine-linux checks it. The iOS side lives in
/// SelfUpdateLive.swift (which certificate, the running build's entitlements, the update source) and InstallRun
/// (serve, hand off, the pending record).
enum SelfUpdate {
    /// The bundle ID FastSign is built with (FastSign/xtool.yml). Signers usually change it.
    static let builtBundleID = "dev.fastsign.app"
    /// FastSign's own URL scheme(s): links like fastsign://source?url= must keep working after an update.
    static let ownSchemes = ["fastsign"]
    /// The check schemes FastSign asks about. An update must keep them in LSApplicationQueriesSchemes, or
    /// canOpenURL always says no and the Library loses track of every app.
    static let checkSchemes = (0..<20).map { String(format: "fsck%02d", $0) }
    /// CFBundleURLName of the check-scheme entry InfoPlistEditor adds to apps it installs.
    static let checkURLName = "dev.fastsign.check"

    // MARK: Versions

    struct Version: Codable, Hashable, Sendable, CustomStringConvertible {
        var short: String     // CFBundleShortVersionString
        var build: String     // CFBundleVersion
        init(short: String, build: String) { self.short = short; self.build = build }
        init?(info: [String: Any]) {
            guard let s = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String else { return nil }
            short = s
            build = info["CFBundleVersion"] as? String ?? s
        }
        var description: String { short == build ? short : "\(short) (\(build))" }
    }

    enum Order: Equatable, Sendable { case older, same, newer }

    /// `candidate` against `running`: the marketing version first, then the build number, both dotted numbers.
    static func order(_ candidate: Version, against running: Version) -> Order {
        var c = AppInspector.compareVersions(candidate.short, running.short)
        if c == 0 { c = AppInspector.compareVersions(candidate.build, running.build) }
        return c < 0 ? .older : c > 0 ? .newer : .same
    }

    // MARK: Who FastSign is now

    /// The running FastSign, as the new build has to match it. Built on the iPhone by SelfUpdateLive.
    struct Target: Sendable, Equatable {
        var bundleID: String                  // Bundle.main.bundleIdentifier
        var running: Version
        var teamID: String?                   // signed team-identifier, else the embedded profile's
        var applicationIdentifier: String?    // signed application-identifier (installd compares it on update)
        var keychainGroups: [String] = []     // signed keychain-access-groups, first = default group
        var appGroups: [String] = []          // signed com.apple.security.application-groups
        /// DEBUG (-FSSelfUpdateAllowSame): reinstall the same version, for testing the hand-off.
        var allowSameVersion = false
    }

    /// Is this Info.plist FastSign's? The executable name is fixed by the build; the URL scheme or the check
    /// schemes are there in every FastSign build since A8.
    static func isFastSign(_ info: [String: Any]) -> Bool {
        guard info["CFBundleExecutable"] as? String == "FastSign" else { return false }
        let queries = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        return urlSchemes(info).contains("fastsign") || queries.contains("fsck00")
    }

    static func urlSchemes(_ info: [String: Any]) -> [String] {
        (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    }

    /// The options a self-update signs with, whatever was remembered: FastSign's bundle ID, its links, nothing
    /// customised. `expectedSHA256` is the only thing carried over.
    static func signOptions(_ base: SignOptions, target: Target) -> SignOptions {
        var o = SignOptions()
        o.bundleID = target.bundleID
        o.keepURLSchemes = true
        o.expectedSHA256 = base.expectedSHA256
        return o
    }

    /// Refuses a build that isn't FastSign, or isn't newer than the running one. nil = go ahead.
    static func refusal(info: [String: Any], target: Target) -> (title: String, reason: String)? {
        guard isFastSign(info) else {
            return ("That isn't FastSign", "The update file is another app, so it wasn't signed.")
        }
        guard let v = Version(info: info) else {
            return ("Couldn't read the update", "The update file has no version number.")
        }
        switch order(v, against: target.running) {
        case .newer: return nil
        case .same where target.allowSameVersion: return nil
        case .same: return ("Already up to date", "This is the FastSign you have (\(v)).")
        case .older: return ("That's an older FastSign", "The update is \(v) and this iPhone has \(target.running). FastSign doesn't go back a version.")
        }
    }

    // MARK: Will iOS accept it as an update?

    enum Problem: Equatable, Sendable {
        /// The certificate is from another team: iOS refuses to update across teams.
        case otherTeam(running: String, signing: String)
        /// The new application-identifier differs from the installed one: installd refuses the upgrade.
        case appID(running: String, new: String)

        var title: String { "Can't update FastSign with this certificate" }
        var reason: String {
            switch self {
            case let .otherTeam(running, signing):
                return "FastSign on this iPhone was signed by team \(running) and this certificate is team \(signing). iOS won't update an app across teams. Add the certificate FastSign was installed with, or delete FastSign and install it again, which deletes your certificates and Library."
            case let .appID(running, new):
                return "This certificate signs FastSign as \(new), but it was installed as \(running). iOS would refuse the update. Use a certificate that covers \(running)."
            }
        }
    }

    /// What iOS would say about this certificate updating the running FastSign. Empty = it should take it.
    static func problems(target: Target, profileTeam: String, profileAppID: String) -> [Problem] {
        var out: [Problem] = []
        if let team = target.teamID, !team.isEmpty, !profileTeam.isEmpty, team != profileTeam {
            out.append(.otherTeam(running: team, signing: profileTeam))
        }
        // Wildcard: TEAM.<bundle ID>. Explicit (EntitlementPlanner B5): the profile's App ID, whatever the bundle.
        let new = profileAppID.hasSuffix("*") ? "\(profileTeam).\(target.bundleID)" : profileAppID
        if out.isEmpty, let running = target.applicationIdentifier, !running.isEmpty, running != new {
            out.append(.appID(running: running, new: new))
        }
        return out
    }

    // MARK: Which certificate

    struct Candidate: Sendable, Equatable {
        var id: String                 // Certificate.id: SHA-256 of the leaf
        var profileUUID: String?
        var usable: Bool               // not expired, not known revoked
    }

    enum PickReason: Equatable, Sendable { case installedWith, active }

    /// The certificate FastSign is signed with when it's one of the user's (same leaf, and the same profile when
    /// two match), else the active one. `signerIDs`: the leaf hashes in FastSign's embedded profile (SelfSigner).
    static func pickCertificate(_ certs: [Candidate], signerIDs: [String], ownProfileUUID: String?,
                                activeID: String?) -> (id: String, reason: PickReason)? {
        let signers = Set(signerIDs.map { $0.lowercased() })
        let mine = certs.filter { $0.usable && signers.contains($0.id.lowercased()) }
        if let own = ownProfileUUID, let c = mine.first(where: { $0.profileUUID == own }) { return (c.id, .installedWith) }
        if let c = mine.first { return (c.id, .installedWith) }
        if let a = activeID, certs.contains(where: { $0.id == a }) { return (a, .active) }
        return certs.first.map { ($0.id, .active) }
    }

    // MARK: Info.plist

    /// The main app's Info.plist changes for a self-update, made inside InfoPlistEditor.apply after the bundle ID
    /// rename. `originalID` is the IPA's own CFBundleIdentifier. Returns one log line per change.
    /// - CFBundleIdentifier is the running FastSign's.
    /// - BGTaskSchedulerPermittedIdentifiers start with it (H-dev4, B42), whatever prefix the IPA came with.
    /// - No check-scheme entry (an earlier signer's fsckNN would make FastSign answer its own check, A8).
    /// - fastsign:// and the fsck00 to fsck19 queries are there.
    static func rewriteInfo(_ info: inout [String: Any], target: Target, originalID: String, rel: String = "Info.plist") -> [String] {
        var log: [String] = []
        let id = target.bundleID
        if !id.isEmpty, info["CFBundleIdentifier"] as? String != id {
            log.append("\(rel): CFBundleIdentifier \(info["CFBundleIdentifier"] as? String ?? "none") -> \(id)")
            info["CFBundleIdentifier"] = id
        }
        if let ids = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] {
            let fixed = ids.map { retarget($0, to: id, from: [originalID, builtBundleID]) }
            if fixed != ids {
                log.append("\(rel): BGTaskSchedulerPermittedIdentifiers \(ids.joined(separator: ",")) -> \(fixed.joined(separator: ","))")
                info["BGTaskSchedulerPermittedIdentifiers"] = fixed
            }
        }
        var types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let before = types.count
        types.removeAll { t in
            let schemes = t["CFBundleURLSchemes"] as? [String] ?? []
            return t["CFBundleURLName"] as? String == checkURLName || (!schemes.isEmpty && schemes.allSatisfy(checkSchemes.contains))
        }
        if types.count != before { log.append("\(rel): removed \(before - types.count) check scheme entr\(before - types.count == 1 ? "y" : "ies")") }
        let have = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
        let missing = ownSchemes.filter { !have.contains($0) }
        if !missing.isEmpty {
            types.append(["CFBundleURLName": "dev.fastsign", "CFBundleURLSchemes": missing])
            log.append("\(rel): added URL scheme \(missing.joined(separator: ", "))")
        }
        if types.count != before || !missing.isEmpty { info["CFBundleURLTypes"] = types }
        var queries = info["LSApplicationQueriesSchemes"] as? [String] ?? []
        let absent = checkSchemes.filter { !queries.contains($0) }
        if !absent.isEmpty {
            queries += absent
            info["LSApplicationQueriesSchemes"] = queries
            log.append("\(rel): added \(absent.count) check schemes to LSApplicationQueriesSchemes")
        }
        return log
    }

    /// A background task identifier under `bundleID`: a known prefix swapped, else FastSign's `.install.*` tail kept.
    static func retarget(_ task: String, to bundleID: String, from prefixes: [String]) -> String {
        guard !bundleID.isEmpty, !task.hasPrefix(bundleID + ".") else { return task }
        for p in prefixes where !p.isEmpty && task.hasPrefix(p + ".") { return bundleID + task.dropFirst(p.count) }
        if let r = task.range(of: ".install.") { return bundleID + task[r.lowerBound...] }
        return task
    }

    // MARK: Entitlements

    /// The main bundle keeps the running FastSign's keychain groups (in order: the first is where Keychain items
    /// go by default) and App Groups, where the profile allows them. Anything it can't keep is logged.
    static func pinEntitlements(_ plan: inout SigningPlan, target: Target, profile: ProvisioningProfile) {
        guard let i = plan.bundles.firstIndex(where: { $0.relativePath == "/" }) else { return }
        var e = plan.bundles[i].entitlements
        let team = profile.teamID
        let allowedKC = profile.entitlements["keychain-access-groups"] as? [String] ?? ["\(team).*"]
        // The running copy's groups exactly, wildcards and order included. The Keychain items (certificate
        // passwords) were saved under its default group, so changing the first group or dropping TEAM.* loses them.
        // Unlike ordinary apps (F#575), FastSign must match its own previous signature.
        let keepKC = target.keychainGroups
        if !keepKC.isEmpty {
            let ok = keepKC.filter { g in allowedKC.contains { Entitlements.matches(pattern: $0, value: g) } }
            for g in keepKC where !ok.contains(g) {
                plan.log.append("Self-update: can't keep keychain group \(g); the certificate doesn't allow it.")
            }
            let planned = e["keychain-access-groups"] as? [String] ?? []
            let merged = ok + planned.filter { g in !ok.contains { Entitlements.matches(pattern: $0, value: g) } }
            if !merged.isEmpty, merged != planned {
                e["keychain-access-groups"] = merged
                plan.log.append("Self-update: keychain groups \(merged.joined(separator: ", "))")
            }
        }
        if !target.appGroups.isEmpty {
            let granted = profile.appGroups
            let ok = target.appGroups.filter { g in granted.contains("*") || granted.contains(g) }
            for g in target.appGroups where !ok.contains(g) {
                plan.log.append("Self-update: can't keep App Group \(g); the certificate doesn't grant it.")
            }
            let planned = e["com.apple.security.application-groups"] as? [String] ?? []
            let merged = ok + planned.filter { !ok.contains($0) }
            if !merged.isEmpty, merged != planned {
                e["com.apple.security.application-groups"] = merged
                plan.log.append("Self-update: App Groups \(merged.joined(separator: ", "))")
            }
        }
        plan.bundles[i].entitlements = e
    }

    // MARK: The pending record

    /// Written before Apple's prompt opens and kept until the next launch, because the update ends with FastSign
    /// closing (handed off on iOS 26+, killed by iOS before). The next launch compares versions.
    struct Pending: Codable, Equatable, Sendable {
        enum Stage: String, Codable, Sendable {
            case prompt       // Apple's prompt is open
            case sent         // iOS has every byte of the signed app
            case handedOff    // FastSign is getting out of the way
        }
        var bundleID: String
        var from: Version
        var to: Version
        var startedAt: Date
        var stage: Stage = .prompt
        /// The install log up to the hand-off, for Copy Log after the relaunch (device tests).
        var log: [String] = []
    }

    enum Outcome: Equatable, Sendable {
        case updated(Version)            // the new build is running
        case notApplied(Version)         // still the old build: iOS didn't apply it
        case stale                       // too old, another app, or something else since: say nothing
    }

    static let pendingLifetime: TimeInterval = 24 * 3600

    static func outcome(_ p: Pending, running: Version, bundleID: String, now: Date) -> Outcome {
        guard p.bundleID == bundleID, now.timeIntervalSince(p.startedAt) < pendingLifetime else { return .stale }
        if order(running, against: p.to) == .same { return .updated(p.to) }
        if order(running, against: p.from) == .same { return .notApplied(p.from) }
        return .stale
    }

    /// What the next launch says. nil for nothing.
    static func notice(_ o: Outcome) -> (title: String, message: String)? {
        switch o {
        case .updated(let v): return ("FastSign updated", "Now on \(v). Your certificates and apps are still here.")
        case .notApplied(let v): return ("FastSign wasn't updated", "It's still on \(v). Try again from Settings.")
        case .stale: return nil
        }
    }

    /// One JSON file, written atomically, so a kill straight after a save still leaves a whole record.
    struct PendingStore: Sendable {
        var url: URL
        func load() -> Pending? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            return try? d.decode(Pending.self, from: data)
        }
        func save(_ p: Pending) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            var p = p
            if p.log.count > 300 { p.log = Array(p.log.suffix(300)) }
            try e.encode(p).write(to: url, options: .atomic)
        }
        func clear() { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Hand-off

    /// How FastSign gets out of the way once iOS has the whole update. iOS 26+ stages an update to a running app
    /// until it exits (seen with pymobiledevice3); before 26 iOS may kill FastSign by itself. One place to change
    /// after device tests: the defaults here, or `-FSSelfUpdateHandOff`, `-FSSelfUpdateSettle`,
    /// `-FSSelfUpdateExitDelay` in DEBUG builds.
    struct HandOff: Equatable, Sendable {
        enum Action: String, Sendable, CaseIterable {
            case suspendThenExit = "suspend-exit"   // to the Home Screen, then exit
            case suspend                            // to the Home Screen only (the process lives on, keep-alive)
            case exit                               // exit where it stands
            case stay                               // do nothing (manual tests: swipe FastSign away yourself)
        }
        var action: Action = .suspendThenExit
        /// After the last byte, before acting: lets the socket drain and installd close the file.
        var settle: TimeInterval = 1.5
        /// suspendThenExit: from the Home Screen to exit.
        var exitDelay: TimeInterval = 1.0
        /// Bytes still missing and none for this long after iOS asked for the app: iOS may be waiting for FastSign
        /// to leave before it fetches. Suspend (never exit: the server has to keep serving) and keep watching.
        var stallBeforeSuspend: TimeInterval = 8

        static func standard(iOSMajor: Int) -> HandOff {
            // Same everywhere for now: before 26 iOS usually kills FastSign first and this never runs.
            _ = iOSMajor
            return HandOff()
        }

        /// DEBUG overrides; unknown or missing values keep the base.
        func overridden(action a: String?, settle s: Double?, exitDelay x: Double?) -> HandOff {
            var h = self
            if let a, let act = Action(rawValue: a.lowercased()) { h.action = act }
            if let s, s >= 0, s < 120 { h.settle = s }
            if let x, x >= 0, x < 120 { h.exitDelay = x }
            return h
        }
    }

    // MARK: Where updates come from (pluggable, hosting not decided)

    /// One newer build. `version` is nil for a bare IPA link (known after the download; the pipeline still refuses
    /// anything not newer).
    struct Offer: Equatable, Sendable {
        var version: Version?
        var location: Location
        var sizeBytes: Int64?
        var sha256: String?
        /// A line or two about what's new, from the feed's "notes".
        var notes: String? = nil
    }

    /// The launch check's alert ("FastSign 1.3 is available"): only for a real, newer version the user hasn't
    /// skipped, and at most once a day (Later waits a day; Skip This Version waits for the next one).
    static func shouldPrompt(_ offer: Offer, running: Version, skipped: String?, lastPrompt: Date?, now: Date) -> Bool {
        guard let v = offer.version, order(v, against: running) == .newer else { return false }
        if let skipped, skipped == v.description { return false }
        if let lastPrompt, now.timeIntervalSince(lastPrompt) < 86_400 { return false }
        return true
    }

    enum Location: Equatable, Sendable {
        case remote(URL)      // an IPA to download
        case file(URL)        // an IPA inside FastSign's container
    }

    /// Where to look: a feed (JSON describing the latest build), an IPA link, or a file in the container.
    enum Source: Equatable, Sendable {
        case feed(URL)
        case ipa(URL)
        case file(URL)
    }

    /// The feed's JSON: {"version": "1.2", "build": "7", "url": "FastSign-1.2.ipa", "size": 123, "sha256": "…",
    /// "notes": "What's new, a line or two"}.
    /// `url` may be relative to the feed. https only (http only for a local network test feed, `allowHTTP`).
    static func parseFeed(_ data: Data, feedURL: URL, allowHTTP: Bool = false) -> Offer? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let short = (o["version"] as? String)?.trimmingCharacters(in: .whitespaces), !short.isEmpty,
              let link = o["url"] as? String, let url = URL(string: link, relativeTo: feedURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "https" || (allowHTTP && scheme == "http") else { return nil }
        let build = (o["build"] as? String) ?? (o["build"] as? Int).map(String.init) ?? short
        let size = (o["size"] as? Int).map(Int64.init) ?? (o["size"] as? Int64)
        let sha = (o["sha256"] as? String)?.lowercased()
        let validSHA = sha.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
        let notes = (o["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Offer(version: Version(short: short, build: build), location: .remote(url), sizeBytes: size, sha256: validSHA,
                     notes: notes?.isEmpty == false ? String(notes!.prefix(400)) : nil)
    }

    /// The DEBUG `-FSSelfUpdate` value: an http(s) link to an IPA or a .json feed, a file URL, or a path relative to
    /// the container (`Documents/FastSign.ipa`). Files must be inside `home` (the app container).
    static func source(fromArgument raw: String, home: String) -> Source? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard url.host != nil else { return nil }
            return url.pathExtension.lowercased() == "json" ? .feed(url) : .ipa(url)
        }
        let path: String
        if let url = URL(string: s), url.isFileURL { path = url.path }
        else if s.hasPrefix("/") { path = s }
        else { path = (home as NSString).appendingPathComponent(s) }
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        return .file(file)
    }
}
