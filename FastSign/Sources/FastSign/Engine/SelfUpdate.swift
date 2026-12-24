import Foundation

/// FastSign updating itself (docs/SELF-UPDATE.md): a newer FastSign IPA is signed with the user's certificate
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

    /// Info.plist key that only beta builds have.
    static let channelKey = "FSReleaseChannel"
    static let betaChannel = "beta"

    // MARK: - Versions

    struct Version: Codable, Hashable, Sendable, CustomStringConvertible {
        var short: String     // CFBundleShortVersionString
        var build: String     // CFBundleVersion
        /// A Beta updates build. Optional so records written without it still read. Never part of the order.
        var beta: Bool?
        var isBeta: Bool { beta == true }
        init(short: String, build: String, beta: Bool = false) {
            self.short = short; self.build = build; self.beta = beta ? true : nil
        }
        init?(info: [String: Any]) {
            guard let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String else { return nil }
            short = version
            build = info["CFBundleVersion"] as? String ?? version
            beta = info[SelfUpdate.channelKey] as? String == SelfUpdate.betaChannel ? true : nil
        }
        var description: String {
            let name = isBeta ? "\(short) Beta" : short
            return short == build ? name : "\(name) (\(build))"
        }
        /// For a title: betas share a marketing version, so theirs keeps the build number.
        var title: String { isBeta ? description : short }
    }

    enum Order: Equatable, Sendable { case older, same, newer }

    /// `candidate` against `running`: the marketing version first, then the build number, both dotted numbers.
    static func order(_ candidate: Version, against running: Version) -> Order {
        var result = AppInspector.compareVersions(candidate.short, running.short)
        if result == 0 { result = AppInspector.compareVersions(candidate.build, running.build) }
        return result < 0 ? .older : result > 0 ? .newer : .same
    }

    // MARK: - Who FastSign is now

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
        /// Return to Stable: the one older version that may be installed. nil everywhere else.
        var returningTo: Version?
    }

    /// Is this Info.plist FastSign's? The executable name is fixed by the build, and every FastSign build has the
    /// URL scheme or the check schemes.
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
        var options = SignOptions()
        options.bundleID = target.bundleID
        options.keepURLSchemes = true
        options.expectedSHA256 = base.expectedSHA256
        return options
    }

    /// Refuses a build that isn't FastSign, or isn't newer than the running one (Return to Stable aside).
    /// nil = go ahead.
    static func refusal(info: [String: Any], target: Target) -> (title: String, reason: String)? {
        guard isFastSign(info) else {
            return ("That isn't FastSign", "The update file is another app, so it wasn't signed.")
        }
        guard let version = Version(info: info) else {
            return ("Couldn't read the update", "The update file has no version number.")
        }
        switch order(version, against: target.running) {
        case .newer: return nil
        case .same where target.allowSameVersion: return nil
        case .same: return ("Already up to date", "This is the FastSign you have (\(version)).")
        case .older where target.returningTo.map { order(version, against: $0) == .same && !version.isBeta } ?? false: return nil
        case .older: return ("That's an older FastSign", "The update is \(version) and this iPhone has \(target.running). FastSign doesn't go back a version.")
        }
    }

    // MARK: - Will iOS accept it as an update?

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

    /// The application-identifier the update is signed with: the running one while the profile covers it, since installd
    /// compares the two as text. Some signers copy the profile's in as it stands ("TEAM.com.*"), and then the update
    /// needs exactly that.
    static func appID(target: Target, profileTeam: String, profileAppID: String) -> String {
        if let running = target.applicationIdentifier, !running.isEmpty,
           Entitlements.matches(pattern: profileAppID, value: running) { return running }
        return InstallAttempt.appID(profile: profileAppID, team: profileTeam, bundleID: target.bundleID)
    }

    /// What iOS would say about this certificate updating the running FastSign. Empty = it should take it.
    static func problems(target: Target, profileTeam: String, profileAppID: String) -> [Problem] {
        var problems: [Problem] = []
        if let team = target.teamID, !team.isEmpty, !profileTeam.isEmpty, team != profileTeam {
            problems.append(.otherTeam(running: team, signing: profileTeam))
        }
        let new = appID(target: target, profileTeam: profileTeam, profileAppID: profileAppID)
        if problems.isEmpty, let running = target.applicationIdentifier, !running.isEmpty, running != new {
            problems.append(.appID(running: running, new: new))
        }
        return problems
    }

    // MARK: - Which certificate

    struct Candidate: Sendable, Equatable {
        var id: String                 // Certificate.id: starts with the SHA-256 of the leaf
        var profileUUID: String?
        var usable: Bool               // not expired, not known revoked
        var fits = true                // iOS would accept it over the running FastSign (team and App ID)
    }

    enum PickReason: Equatable, Sendable { case installedWith, active }

    /// The certificate FastSign is signed with when it's one of the user's (same leaf, and the same profile when
    /// two match), else the active one. `signerIDs`: the leaf hashes in FastSign's embedded profile (SelfSigner).
    static func pickCertificate(_ certs: [Candidate], signerIDs: [String], ownProfileUUID: String?,
                                activeID: String?) -> (id: String, reason: PickReason)? {
        let signers = Set(signerIDs.map { $0.lowercased() })
        let mine = certs.filter { $0.usable && signers.contains(Certificate.leafID($0.id).lowercased()) }
        if let own = ownProfileUUID, let cert = mine.first(where: { $0.profileUUID == own }) { return (cert.id, .installedWith) }
        if let cert = mine.first(where: \.fits) ?? mine.first { return (cert.id, .installedWith) }
        if let activeID, certs.contains(where: { $0.id == activeID }) { return (activeID, .active) }
        return certs.first.map { ($0.id, .active) }
    }

    // MARK: - Info.plist

    /// The main app's Info.plist changes for a self-update, made inside InfoPlistEditor.apply after the bundle ID
    /// rename. `originalID` is the IPA's own CFBundleIdentifier. Returns one log line per change.
    /// - CFBundleIdentifier is the running FastSign's.
    /// - BGTaskSchedulerPermittedIdentifiers start with it, whatever prefix the IPA came with.
    /// - No check-scheme entry (an earlier signer's fsckNN would make FastSign answer its own check).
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
        types.removeAll { entry in
            let schemes = entry["CFBundleURLSchemes"] as? [String] ?? []
            return entry["CFBundleURLName"] as? String == checkURLName || (!schemes.isEmpty && schemes.allSatisfy(checkSchemes.contains))
        }
        let removed = before - types.count
        if removed > 0 { log.append("\(rel): removed \(removed) check scheme entr\(removed == 1 ? "y" : "ies")") }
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
        for prefix in prefixes where !prefix.isEmpty && task.hasPrefix(prefix + ".") { return bundleID + task.dropFirst(prefix.count) }
        if let tail = task.range(of: ".install.") { return bundleID + task[tail.lowerBound...] }
        return task
    }

    // MARK: - Entitlements

    /// The main bundle keeps the running FastSign's keychain groups (in order: the first is where Keychain items
    /// go by default) and App Groups, where the profile allows them. Anything it can't keep is logged.
    static func pinEntitlements(_ plan: inout SigningPlan, target: Target, profile: ProvisioningProfile) {
        guard let main = plan.bundles.firstIndex(where: { $0.relativePath == "/" }) else { return }
        var entitlements = plan.bundles[main].entitlements
        let appID = appID(target: target, profileTeam: profile.teamID, profileAppID: profile.applicationIdentifier)
        if entitlements["application-identifier"] as? String != appID {
            entitlements["application-identifier"] = appID
            plan.log.append("Self-update: application-identifier \(appID), as installed")
        }
        let allowedKeychain = profile.entitlements["keychain-access-groups"] as? [String] ?? ["\(profile.teamID).*"]
        // The running copy's groups exactly, wildcards and order included. The Keychain items (certificate
        // passwords) were saved under its default group, so changing the first group or dropping TEAM.* loses them.
        // Unlike ordinary apps, FastSign must match its own previous signature.
        let keepKeychain = target.keychainGroups
        if !keepKeychain.isEmpty {
            let kept = keepKeychain.filter { group in allowedKeychain.contains { Entitlements.matches(pattern: $0, value: group) } }
            for group in keepKeychain where !kept.contains(group) {
                plan.log.append("Self-update: can't keep keychain group \(group); the certificate doesn't allow it.")
            }
            let planned = entitlements["keychain-access-groups"] as? [String] ?? []
            let merged = kept + planned.filter { group in !kept.contains { Entitlements.matches(pattern: $0, value: group) } }
            if !merged.isEmpty, merged != planned {
                entitlements["keychain-access-groups"] = merged
                plan.log.append("Self-update: keychain groups \(merged.joined(separator: ", "))")
            }
        }
        if !target.appGroups.isEmpty {
            let granted = profile.appGroups
            let kept = target.appGroups.filter { granted.contains("*") || granted.contains($0) }
            for group in target.appGroups where !kept.contains(group) {
                plan.log.append("Self-update: can't keep App Group \(group); the certificate doesn't grant it.")
            }
            let planned = entitlements["com.apple.security.application-groups"] as? [String] ?? []
            let merged = kept + planned.filter { !kept.contains($0) }
            if !merged.isEmpty, merged != planned {
                entitlements["com.apple.security.application-groups"] = merged
                plan.log.append("Self-update: App Groups \(merged.joined(separator: ", "))")
            }
        }
        plan.bundles[main].entitlements = entitlements
    }

    // MARK: - The pending record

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
        /// The install log up to the hand-off, for Copy Log after the relaunch.
        var log: [String] = []
    }

    enum Outcome: Equatable, Sendable {
        case updated(Version)            // the new build is running
        case returned(Version)           // Return to Stable: the older build is running
        case notApplied(Version)         // still the old build: iOS didn't apply it
        case stale                       // too old, another app, or something else since: say nothing
    }

    static let pendingLifetime: TimeInterval = 24 * 3600

    static func outcome(_ pending: Pending, running: Version, bundleID: String, now: Date) -> Outcome {
        guard pending.bundleID == bundleID, now.timeIntervalSince(pending.startedAt) < pendingLifetime else { return .stale }
        if order(running, against: pending.to) == .same {
            return order(pending.to, against: pending.from) == .older ? .returned(running) : .updated(running)
        }
        if order(running, against: pending.from) == .same { return .notApplied(running) }
        return .stale
    }

    /// What the next launch says. nil for nothing.
    static func notice(_ outcome: Outcome) -> (title: String, message: String)? {
        switch outcome {
        case .updated(let version): return ("FastSign updated", "Now on \(version). Your certificates and apps are still here.")
        case .returned(let version): return ("You're back on Stable", "Now on \(version). Your certificates and apps are still here.")
        case .notApplied(let version): return ("FastSign wasn't updated", "It's still on \(version). Try again from Settings.")
        case .stale: return nil
        }
    }

    /// One JSON file, written atomically, so a kill straight after a save still leaves a whole record.
    struct PendingStore: Sendable {
        var url: URL
        func load() -> Pending? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(Pending.self, from: data)
        }
        func save(_ pending: Pending) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var pending = pending
            if pending.log.count > 300 { pending.log = Array(pending.log.suffix(300)) }
            try encoder.encode(pending).write(to: url, options: .atomic)
        }
        func clear() { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Which iOS can do it

    /// Before iOS 26, iOS closes FastSign as it starts updating it. FastSign is what serves the update, so the install
    /// ends in "Unable to Install". There the update comes from the website instead, installed over this copy.
    static func updatesItself(iOSMajor: Int) -> Bool { iOSMajor >= 26 }

    static func browserSteps(iOSMajor: Int) -> String {
        "FastSign can't update itself on iOS \(iOSMajor). On the website, tap Install from browser and use the same certificate as before.\n\nDon't delete FastSign first. It updates in place, so your apps and certificates stay."
    }

    // MARK: - Hand-off

    /// How FastSign gets out of the way once iOS has the whole update. iOS 26+ stages an update to a running app
    /// until it exits; before 26 iOS may kill FastSign by itself. Tune with the defaults here, or
    /// `-FSSelfUpdateHandOff`, `-FSSelfUpdateSettle` and `-FSSelfUpdateExitDelay` in DEBUG builds.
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
            // Only iOS 26+ gets this far (SelfUpdate.updatesItself), and it's the same on each of them.
            _ = iOSMajor
            return HandOff()
        }

        /// DEBUG overrides; unknown or missing values keep the base.
        func overridden(action: String?, settle: Double?, exitDelay: Double?) -> HandOff {
            var result = self
            if let action, let parsed = Action(rawValue: action.lowercased()) { result.action = parsed }
            if let settle, settle >= 0, settle < 120 { result.settle = settle }
            if let exitDelay, exitDelay >= 0, exitDelay < 120 { result.exitDelay = exitDelay }
            return result
        }
    }

    // MARK: - Where updates come from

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

    /// What the feeds mean for this copy.
    enum Choice: Equatable, Sendable {
        case update(Offer)
        case upToDate(Version)
        /// Beta updates is off but a beta is running: Stable is on offer, never installed by itself.
        case returnToStable(Offer)
    }

    /// Beta updates on: the newest of both feeds, so a beta user also gets a Stable that overtakes the beta. Off:
    /// Stable only. An offer without a version (a DEBUG IPA link) always goes ahead; the pipeline checks it.
    static func choose(stable: Offer?, beta: Offer?, wantsBeta: Bool, running: Version, allowSame: Bool = false) -> Choice? {
        var best = stable
        if wantsBeta, let beta, let version = beta.version {
            if let current = stable {
                if let known = current.version, order(version, against: known) == .newer { best = beta }
            } else {
                best = beta
            }
        }
        guard let offer = best else { return nil }
        guard let version = offer.version else { return .update(offer) }
        switch order(version, against: running) {
        case .newer: return .update(offer)
        case .same: return allowSame ? .update(offer) : .upToDate(version)
        case .older: return running.isBeta && !wantsBeta && !version.isBeta ? .returnToStable(offer) : .upToDate(version)
        }
    }

    /// Why the launch alert keeps quiet for a day. It belongs to the version that was running, so an update that
    /// lands ends it and the next build is offered straight away.
    struct Snooze: Codable, Equatable, Sendable {
        var at: Date
        var running: Version
        /// Update was tapped for this version: only it stays quiet (a cancelled update isn't offered again each time
        /// FastSign opens). nil: Later was tapped, so everything does.
        var only: Version?

        static let length: TimeInterval = 86_400

        func covers(_ version: Version?, running now: Version, at date: Date) -> Bool {
            guard order(now, against: running) == .same, (0..<Self.length).contains(date.timeIntervalSince(at)) else { return false }
            guard let only else { return true }
            return version.map { order($0, against: only) == .same } ?? false
        }
    }

    /// The launch check's alert ("FastSign 1.3 is available"): only for a real, newer version the user hasn't
    /// skipped or snoozed (Later waits a day; Skip This Version waits for the next one).
    static func shouldPrompt(_ offer: Offer, running: Version, skipped: String?, snooze: Snooze?, now: Date) -> Bool {
        guard let version = offer.version, order(version, against: running) == .newer else { return false }
        if let skipped, skipped == version.description { return false }
        return !(snooze?.covers(version, running: running, at: now) ?? false)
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
    /// "notes": "What's new, a line or two"}, plus "channel": "beta" in the beta feed.
    /// `url` may be relative to the feed. https only (http only for a local network test feed, `allowHTTP`).
    static func parseFeed(_ data: Data, feedURL: URL, allowHTTP: Bool = false) -> Offer? {
        guard let feed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let short = (feed["version"] as? String)?.trimmingCharacters(in: .whitespaces), !short.isEmpty,
              let link = feed["url"] as? String, let url = URL(string: link, relativeTo: feedURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "https" || (allowHTTP && scheme == "http") else { return nil }
        let build = (feed["build"] as? String) ?? (feed["build"] as? Int).map(String.init) ?? short
        let size = (feed["size"] as? Int).map(Int64.init) ?? (feed["size"] as? Int64)
        let sha = (feed["sha256"] as? String)?.lowercased()
        let validSHA = sha.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
        let notes = (feed["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let beta = feed["channel"] as? String == betaChannel
        return Offer(version: Version(short: short, build: build, beta: beta), location: .remote(url), sizeBytes: size, sha256: validSHA,
                     notes: notes.flatMap { $0.isEmpty ? nil : String($0.prefix(400)) })
    }

    /// The DEBUG `-FSSelfUpdate` value: an http(s) link to an IPA or a .json feed, a file URL, or a path relative to
    /// the container (`Documents/FastSign.ipa`). Files must be inside `home` (the app container).
    static func source(fromArgument raw: String, home: String) -> Source? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard url.host != nil else { return nil }
            return url.pathExtension.lowercased() == "json" ? .feed(url) : .ipa(url)
        }
        let path: String
        if let url = URL(string: value), url.isFileURL { path = url.path }
        else if value.hasPrefix("/") { path = value }
        else { path = (home as NSString).appendingPathComponent(value) }
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        return .file(file)
    }
}
