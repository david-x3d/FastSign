import CryptoKit
import Foundation
import Observation
import SwiftUI

// Reinstall all: when a certificate is revoked, ends or is about to, or FastSign itself comes back signed
// by a new one, Library offers one action that signs every affected app again with a healthy certificate, one after
// another. Each still needs Apple's prompt; nothing here gets round that.

/// The certificate FastSign itself is signed with, read from its own embedded.mobileprovision.
struct SelfSigner: Codable, Equatable, Sendable {
    /// SHA-256 of each developer certificate in the profile (the same hex as Certificate.id).
    var certificateIDs: [String]
    var teamID: String?
    var expires: Date?

    static let key = "self.signer"
    /// This launch's, read once.
    static let mine = current()

    /// nil on the simulator and in anything without a profile.
    static func current(bundle: Bundle = .main) -> SelfSigner? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    /// The plist sits inside the CMS envelope as plain XML: slice it out rather than verify the signature
    /// (iOS already did that when it let FastSign launch).
    static func parse(_ data: Data) -> SelfSigner? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound],
                                                                      format: nil) as? [String: Any] else { return nil }
        let certs = (plist["DeveloperCertificates"] as? [Data]) ?? []
        let ids = certs.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        guard !ids.isEmpty else { return nil }
        return SelfSigner(certificateIDs: ids, teamID: (plist["TeamIdentifier"] as? [String])?.first,
                          expires: plist["ExpirationDate"] as? Date)
    }

    /// Whether this launch's signer differs from the last one seen, remembering this one. The first launch with this
    /// check is never a change.
    static func changedSinceLastLaunch(defaults: UserDefaults = .standard) -> Bool {
        guard let now = mine else { return false }
        let before = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SelfSigner.self, from: $0) }
        if let data = try? JSONEncoder().encode(now) { defaults.set(data, forKey: key) }
        guard let before else { return false }
        return Set(before.certificateIDs).isDisjoint(with: now.certificateIDs)
    }
}

/// What Library offers: these apps, signed again with `target`.
struct ReinstallOffer: Equatable {
    enum Why: Equatable {
        /// Their certificate was revoked or has ended: they no longer open.
        case dead
        /// Their certificate ends within two weeks, and `target` lasts longer.
        case ending(Date)
        /// A newer certificate is active and outlasts theirs (dismissable: nothing is broken yet).
        case changed
    }
    struct Skip: Equatable, Identifiable {
        var app: InstalledApp
        var reason: String
        var id: String { app.id }
    }

    var target: Certificate
    var apps: [InstalledApp]
    var skipped: [Skip]
    var why: Why
    /// FastSign itself came back signed by another certificate (reinstalled from outside).
    var selfResigned: Bool
    /// The target isn't the active certificate yet: starting switches to it.
    var switches: Bool

    var holder: String { Pass.holder(target) }
    var dismissable: Bool { why == .changed && !selfResigned }

    /// "Reinstall 8 apps with Alex Morgan".
    var buttonTitle: String { "Reinstall \(Self.apps(apps.count)) with \(holder)" }

    static func apps(_ n: Int) -> String { n == 1 ? "1 app" : "\(n) apps" }

    /// The sentence above the button, in plain words.
    var explanation: String {
        let until = Pass.date(target.expires)
        let lead = selfResigned ? "FastSign was reinstalled with a new certificate. " : ""
        let these = apps.count == 1 ? "This app" : "These \(apps.count) apps"
        switch why {
        case .dead:
            return lead + "\(these) stopped opening because their certificate ended or was revoked. Reinstalling signs "
                + "them with \(holder), so they work until \(until)."
        case .ending(let end):
            return lead + "\(these) stop opening on \(Pass.shortDate(end)). Reinstall now to keep them working until \(until)."
        case .changed:
            return lead + "\(these) are signed with an older certificate. Reinstall to keep them working until \(until)."
        }
    }
}

extension AppModel {
    /// The healthy certificate apps should move to: the active one when it's fine, else the one FastSign itself is
    /// signed with (if it's here and fine), else the fine one that lasts longest. nil when none can sign.
    func reinstallTarget() -> Certificate? {
        if let a = activeCertificate, PassStatus(a) == .fine { return a }
        let fine = certificates.filter { PassStatus($0) == .fine }
        if let mine = SelfSigner.mine, let c = fine.first(where: { mine.certificateIDs.contains($0.id) }) { return c }
        return fine.max { $0.expires < $1.expires }
    }

    /// Reinstall all, when there's something worth doing. Apps whose own certificate is revoked or ended, ends within
    /// two weeks, or (once a newer one is active) ends before the target. Two or more apps, so it isn't just a
    /// second Reinstall button for the one row in Needs you; any number once FastSign itself was re-signed.
    func reinstallOffer(now: Date = .now) -> ReinstallOffer? {
        guard let target = reinstallTarget(), !library.isEmpty else { return nil }
        var dead: [InstalledApp] = [], ending: [(InstalledApp, Date)] = [], older: [InstalledApp] = []
        var skipped: [ReinstallOffer.Skip] = []
        for app in library.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let signer = self.signer(for: app)
            guard signer.key != target.id else { continue }
            let state = signer.state(now: now)
            let bucket: Int
            switch state {
            case .revoked, .ended: bucket = 0
            case .ending(let end): bucket = target.expires > end ? 1 : -1
            case .fine:
                // Unknown signer, or one that ends before the target: worth moving once nothing is broken.
                bucket = (signer.expires.map { $0 < target.expires } ?? true) ? 2 : -1
            }
            guard bucket >= 0 else { continue }
            if let why = reinstallBlocker(app, target: target) {
                skipped.append(.init(app: app, reason: why))
                continue
            }
            switch bucket {
            case 0: dead.append(app)
            case 1: if case .ending(let end) = state { ending.append((app, end)) }
            default: older.append(app)
            }
        }
        let why: ReinstallOffer.Why
        var apps: [InstalledApp]
        if !dead.isEmpty {
            why = .dead
            apps = dead + ending.map(\.0)
        } else if let soonest = ending.map(\.1).min() {
            why = .ending(soonest)
            apps = ending.map(\.0)
        } else {
            why = .changed
            apps = older
            if !selfResigned, reinstallDismissed.contains(target.id) { return nil }
        }
        // Dead and ending first; the merely older ones come along once something's being done anyway.
        if why != .changed { apps += older }
        guard apps.count >= (selfResigned ? 1 : 2) else { return nil }
        return ReinstallOffer(target: target, apps: apps, skipped: skipped, why: why, selfResigned: selfResigned,
                              switches: activeCertificate?.id != target.id)
    }

    /// Why an app can't simply be signed again with `target`, in words; nil when it can.
    func reinstallBlocker(_ app: InstalledApp, target: Certificate) -> String? {
        guard canReinstall(app) else {
            return app.downloadURL == nil && catalogue.group(for: app.originalBundleID) == nil
                ? "Imported from a file FastSign no longer has." : "This version is no longer in your sources."
        }
        // iOS won't install over a copy from another team; it has to go first, data and all.
        if app.teamID != target.teamID, isInstalled(record: app) {
            return app.teamID == nil
                ? "FastSign doesn't know who signed it. Delete it from your Home Screen first, then reinstall it here."
                : "Signed by another team. Delete it from your Home Screen first, then reinstall it here."
        }
        return nil
    }

    /// "Not now" on an offer that only moves apps to a newer certificate: hidden for that certificate from then on.
    func dismissReinstallOffer(_ offer: ReinstallOffer) {
        guard offer.dismissable else { return }
        reinstallDismissed.insert(offer.target.id)
        #if DEBUG
        if lensFixture { return }
        #endif
        UserDefaults.standard.set(Array(reinstallDismissed), forKey: Self.reinstallDismissedKey)
    }

    static let reinstallDismissedKey = "reinstall.dismissed"

    // MARK: Running

    /// Signs the offer's apps again, one after another. Switches to the target first if it isn't active.
    func startReinstallAll(_ offer: ReinstallOffer) {
        guard reinstallRun?.isActive != true else { return }
        if offer.switches { setActive(offer.target) }
        let run = ReinstallRun(target: offer.target, apps: offer.apps)
        reinstallRun = run
        resumeReinstallAll()
    }

    /// Runs (or carries on with) whatever is still waiting.
    func resumeReinstallAll() {
        guard let run = reinstallRun else { return }
        run.paused = nil
        run.stopAfterCurrent = false
        for i in run.items.indices where run.items[i].state == .failed { run.items[i].state = .waiting }
        run.task?.cancel()
        run.task = Task { [weak self] in await self?.drive(run) }
    }

    private func drive(_ run: ReinstallRun) async {
        for i in run.items.indices where run.items[i].state == .waiting {
            if Task.isCancelled { return }
            if run.stopAfterCurrent { run.paused = .stopped; return }
            let app = run.items[i].app
            guard let request = reinstallRequest(for: app) else {
                run.items[i].state = .skipped
                continue
            }
            // Wait out an install started some other way (Get, Update) before taking the install screen.
            while isBusy { try? await Task.sleep(for: .milliseconds(400)); if Task.isCancelled { return } }
            run.items[i].state = .running
            start(request)
            #if DEBUG
            if lensFixture { return }
            #endif
            guard let s = session, s.request.bundleID == request.bundleID else {
                run.items[i].state = .failed
                run.paused = .failed(app.name)
                return
            }
            while s.isRunning { try? await Task.sleep(for: .milliseconds(300)); if Task.isCancelled { return } }
            if s.isDone {
                run.items[i].state = .done
            } else if s.failure?.isCancellation == true {
                run.items[i].state = .waiting
                run.paused = .stopped
                return
            } else {
                run.items[i].state = .failed
                run.paused = .failed(app.name)
                return
            }
            // A beat on the finished install before the next one replaces it.
            try? await Task.sleep(for: .milliseconds(1200))
        }
        run.finished = true
        if run.items.allSatisfy({ $0.state == .done }) { selfResigned = false }
    }

    func stopReinstallAllAfterCurrent() { reinstallRun?.stopAfterCurrent = true }

    func closeReinstallRun() {
        reinstallRun?.task?.cancel()
        reinstallRun = nil
    }

    // MARK: FastSign re-signed

    /// At launch: FastSign itself is signed by a different certificate than last time (reinstalled from outside, often
    /// because the old one was revoked). Library leads with that, and every certificate is checked with Apple so
    /// revoked apps show as revoked straight away.
    func noteSelfSigner() {
        #if DEBUG
        if lensFixture { return }
        #endif
        guard SelfSigner.changedSinceLastLaunch() else { return }
        selfResigned = true
        Task { for c in certificates { await checkRevocation(c) } }
    }
}

/// One Reinstall all, in progress or finished.
@MainActor
@Observable
final class ReinstallRun {
    enum State: Equatable { case waiting, running, done, failed, skipped }
    enum Pause: Equatable {
        /// Stopped by you: Stop after this one, or Cancel on the install screen.
        case stopped
        /// An install failed; the rest wait.
        case failed(String)
    }
    struct Item: Identifiable, Equatable {
        var app: InstalledApp
        var state: State = .waiting
        var id: String { app.id }
    }

    let target: Certificate
    var items: [Item]
    var paused: Pause?
    var stopAfterCurrent = false
    var finished = false
    @ObservationIgnored var task: Task<Void, Never>?

    init(target: Certificate, apps: [InstalledApp]) {
        self.target = target
        items = apps.map { Item(app: $0) }
    }

    var total: Int { items.count }
    var doneCount: Int { items.filter { $0.state == .done }.count }
    var remaining: Int { items.filter { $0.state == .waiting || $0.state == .failed }.count }
    var current: Item? { items.first { $0.state == .running } }
    /// 1-based position of the one installing now, for "Reinstalling 3 of 8".
    var position: Int { (items.firstIndex { $0.state == .running } ?? doneCount) + 1 }
    var isActive: Bool { !finished && paused == nil }
}
