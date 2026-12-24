#if DEBUG
import SwiftUI

/// DEBUG lenses for the install screen, its failure screens and pre-install warnings. Nothing is signed or
/// installed. Each uses a real catalogue build: YouTube's Best Pick when the feed has it.
///   `-FSLens install-<state>`       the install screen frozen at download, sign, wait, installing, fail or done
///   `-FSLens install-play`          the same script in real time from the start, to watch the morphs
///   `-FSLens install-fail-team`     refused: another developer's copy is installed
///   `-FSLens install-fail-device`   refused: this iPhone isn't in the profile
///   `-FSLens install-fail-revoked`  refused: the certificate was revoked
///   `-FSLens install-fail-hidden`   refused where iOS hides other apps: there may be a copy FastSign cannot see
///   `-FSLens install-fail-slow`     iOS was still installing it when FastSign stopped waiting
///   `-FSLens install-fail-unknown`  refused with nothing known (lists Apple's agreement)
///   `-FSLens install-warn-team`     the app page with the "delete the old copy first" warning before Get
///   `-FSLens install-queued`        iOS keeping the install waiting for its turn
///   `-FSLens background-progress`   the install screen signing, with the "you can leave" line
/// On the signing screen (`-FSSigning YES`, or `NO` for the older one; otherwise as Settings has it) also:
///   `-FSLens install-classic`       handed over to the classic signer
///   `-FSLens install-close`         waiting for the old copy to be closed
///   `-FSLens install-notes`         done, with something left out of the app
///   `-FSLens install-fail-stalled`  iOS stopped part way
///   `-FSLens install-play-classic`, `install-play-ahead`   the same in real time, slowly or with nothing left to sign
///   `-FSSize 375,667,20,0` lays it out for another screen, `-FSPrompt YES` draws a stand-in for Apple's prompt,
///   `-FSWave 0.3` holds the wave there, `-FSFrames YES` prints how the last one ran
extension AppModel {
    /// YouTube's Best Pick (or the first pick), once the catalogue has fully loaded. `-FSLensApp` picks another app.
    private func lensBuild() async -> CatalogueBuild? {
        for _ in 0..<200 where !catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let wanted = await lensAppID(default: "com.google.ios.youtube")
        return catalogue.picks.first { $0.bundleID.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? catalogue.group(for: wanted)?.newest
            ?? catalogue.picks.first
    }

    /// Real-feeling timings for a 146 MB app up to the start of signing: download 4.6 s, prepare 1.3 s.
    private static func lensScriptToSigning(total: Int64) -> [(Double, InstallStage)] {
        [(0, .queued)]
            + (0...10).map { (4.6 * Double($0) / 10, .downloading(received: total * Int64($0) / 10, total: total)) }
            + [(4.6, .preparing), (5.9, .signing(fraction: 0))]
    }

    static var lensSigningScreen: Bool {
        UserDefaults.standard.object(forKey: "FSSigning") == nil ? BurrowSigner.enabled : UserDefaults.standard.bool(forKey: "FSSigning")
    }

    /// The signing screen's states. Its figures are what Burrow took over the same app on an iPhone 17 Pro Max.
    private func openSigningLens(_ name: String, _ request: InstallRequest, total: Int64) async {
        let defaults = UserDefaults.standard
        let first = !defaults.bool(forKey: "FSNotFirst")
        let done = InstallSession.Signed(files: 2914, seconds: 0.41)
        let play = name.hasPrefix("install-play")
        let session = InstallSession(request: request, isFirstInstall: first, startedAt: Date().addingTimeInterval(play ? 0 : -12), usesSigningScreen: true)
        func download(_ share: Double) { session.apply(.downloading(received: Int64(Double(total) * share), total: total)) }
        func sign() { session.hear(.began); session.apply(.preparing); session.apply(.signing(fraction: 0)) }
        func signed() { sign(); session.hear(.signed(files: done.files, seconds: done.seconds)); session.apply(.openingPrompt) }
        func fail(_ title: String, _ reason: String, _ action: String?) {
            session.apply(.failed(InstallFailure(title: title, reason: reason, action: action, log: "lens")))
        }
        if play { return await playSigning(name, session, total: total, done: done) }
        session.frozenWave = 1
        switch name {
        case "install-start": session.frozenWave = 0
        case "install-download": download(0.6); session.frozenWave = 0
        case "install-fail": download(0.6); session.frozenWave = 0
            fail("Download failed", "The download stopped before it finished.", "Try Again")
        case "install-sign": download(1); sign(); session.frozenWave = defaults.object(forKey: "FSWave") == nil ? 0.55 : defaults.double(forKey: "FSWave")
            session.hear(.signed(files: done.files, seconds: done.seconds))
        case "install-classic": download(1); sign(); session.hear(.classic); session.frozenWave = nil
        case "install-wait": download(1); signed(); session.apply(.waitingForApproval)
        case "install-installing": download(1); signed(); session.apply(.waitingForApproval); session.apply(.installing(fraction: 0.62))
        case "install-waiting": download(1); signed(); session.apply(.waitingForApproval); session.apply(.waitingForIOS)
        case "install-close": download(1); signed(); session.apply(.waitingForApproval); session.apply(.waitingForClose(fraction: 0.8))
        case "install-fail-stalled": download(1); signed(); session.apply(.waitingForApproval); session.apply(.installing(fraction: 0.62))
            fail("Install stalled", "iOS stopped copying the app part way.", "Try Again")
        case "install-notes": download(1); signed(); session.apply(.waitingForApproval)
            session.apply(.done(seconds: 19, notes: ["Removed the share extension: it's still encrypted from the App Store."]))
        default: download(1); signed(); session.apply(.waitingForApproval); session.apply(.done(seconds: 19))
        }
        showLensSession(session)
    }

    private func playSigning(_ name: String, _ live: InstallSession, total: Int64, done: InstallSession.Signed) async {
        func wait(_ seconds: Double) async -> Bool { try? await Task.sleep(for: .seconds(seconds)); return session === live }
        showLensSession(live)
        let ahead = name == "install-play-ahead"
        if !ahead {
            for i in 0...60 {
                live.receive(.downloading(received: total * Int64(i) / 60, total: total))
                guard await wait(3.2 / 60) else { return }
            }
        } else { guard await wait(0.05) else { return } }
        let began = Date()
        live.hashed = { min(1, Date().timeIntervalSince(began) / (ahead ? 0.001 : 0.3)) }
        live.hear(.began)
        live.receive(.preparing)
        if name == "install-play-classic" {
            guard await wait(0.2) else { return }
            live.hear(.classic)
            guard await wait(3) else { return }
            live.receive(.signing(fraction: 0))
            guard await wait(3) else { return }
            live.receive(.verifying)
            guard await wait(4) else { return }
            live.hear(.signed(files: done.files, seconds: Date().timeIntervalSince(began)))
        } else {
            guard await wait(ahead ? 0.005 : 0.25) else { return }
            live.receive(.signing(fraction: 0))
            guard await wait(ahead ? 0.005 : done.seconds - 0.25) else { return }
            live.hear(.signed(files: done.files, seconds: done.seconds))
        }
        live.receive(.openingPrompt)
        guard await wait(0.6) else { return }
        live.receive(.waitingForApproval)
        guard await wait(4) else { return }
        for i in 0...30 {
            live.receive(.installing(fraction: Double(i) / 30))
            guard await wait(0.12) else { return }
        }
        live.receive(.done(seconds: 12))
    }

    func openInstallLens(_ name: String) async {
        showOnboarding = false
        // Wait for the grouped catalogue too, so the icon is the app's best artwork, as on the Best Pick card.
        let build = await lensBuild()
        // Apple's artwork replaces the repo icon a moment after the catalogue loads: wait until the icon settles.
        var icon = build.flatMap { catalogue.iconURL(for: $0) }
        var steady = 0
        for _ in 0..<60 where steady < 8 {
            try? await Task.sleep(for: .milliseconds(250))
            let now = build.flatMap { catalogue.iconURL(for: $0) }
            steady = now == icon ? steady + 1 : 0
            icon = now
        }
        guard let build else { return }
        let request = request(for: build)
        let total = request.sizeBytes ?? 146_182_910
        if Self.lensSigningScreen { return await openSigningLens(name, request, total: total) }
        // Then sign 3.8 s, verify 0.3 s, Apple's prompt 4.2 s, install 5.2 s.
        let script = Self.lensScriptToSigning(total: total)
            + [(7.4, .signing(fraction: 0.4)), (9.7, .verifying), (10.0, .waitingForApproval),
               (14.2, .installing(fraction: 0)), (17.4, .installing(fraction: 0.62)), (19.4, .done(seconds: 19.4))]
        let stopAt: Double
        var last: InstallStage?
        switch name {
        case "install-download", "install-fail":
            stopAt = 2.8
            last = .downloading(received: total * 6 / 10, total: total)
        case "install-sign": stopAt = 7.4
        case "install-wait": stopAt = 10.0
        case "install-installing": stopAt = 17.4
        default: stopAt = 19.4
        }
        let start = Date().addingTimeInterval(-stopAt)
        let frozen = InstallSession(request: request, isFirstInstall: true, startedAt: start, usesSigningScreen: false)
        for (time, stage) in script where time < stopAt || (time == stopAt && last == nil) {
            frozen.apply(stage, at: start.addingTimeInterval(time))
        }
        if let last { frozen.apply(last, at: start.addingTimeInterval(stopAt)) }
        if name == "install-fail" {
            frozen.apply(.failed(InstallFailure(title: "Download failed", reason: "The download stopped before it finished.",
                                                action: "Try Again", log: "lens: download stopped at 60%")),
                         at: start.addingTimeInterval(stopAt + 0.4))
        }
        showLensSession(frozen)
        guard name == "install-play" else { return }
        let live = InstallSession(request: request, isFirstInstall: true, usesSigningScreen: false)
        showLensSession(live)
        var clock = 0.0
        for (time, stage) in script {
            var wait = time - clock
            if case .installing(let fraction) = stage, fraction == 0 { wait += 4 }   // Apple's prompt stays up a little longer
            try? await Task.sleep(for: .seconds(max(0, wait)))
            clock = time
            guard session === live else { return }
            live.receive(stage)
        }
    }

    func openInstallDiagnosisLens(_ name: String) async {
        showOnboarding = false
        guard let build = await lensBuild() else { return }
        let request = request(for: build)

        if name == "install-warn-team" {
            installWarnLens = [PreflightCheck(id: "app.installed", label: "Installed", value: build.version, level: .warning,
                                              detail: LiveEngine.otherTeamDetail)]
            tab = .browse
            try? await Task.sleep(for: .milliseconds(300))
            pendingAppBundleID = build.bundleID
            return
        }

        let total = request.sizeBytes ?? 146_182_910
        let signing = Self.lensSigningScreen
        if signing, name == "install-fail-stalled" || name == "install-queued" {
            return await openSigningLens(name == "install-queued" ? "install-waiting" : name, request, total: total)
        }
        let start = Date().addingTimeInterval(-20)
        let lens = InstallSession(request: request, isFirstInstall: false, startedAt: start, usesSigningScreen: signing)
        if signing, name != "background-progress" { lens.frozenWave = 1 }
        var script = Self.lensScriptToSigning(total: total)

        lens.hear(.began)
        if name == "background-progress" {
            lens.hear(.classic)
            for (time, stage) in script { lens.apply(stage, at: start.addingTimeInterval(time)) }
            lens.forceLeaveHint = true
            showLensSession(lens)
            for step in 0...40 {
                guard session === lens else { return }
                let stage = InstallStage.signing(fraction: Double(step) / 40)
                lens.receive(stage)
                try? await Task.sleep(for: .seconds(1))
            }
            lens.receive(.verifying)
            return
        }

        script += [(7.4, .signing(fraction: 0.6)), (9.7, .verifying), (9.9, .openingPrompt), (10.0, .waitingForApproval),
                   (14.2, .installing(fraction: 0)), (17.4, .installing(fraction: 0.62))]
        if name == "install-queued" { script.removeLast() }
        lens.hear(.signed(files: 2914, seconds: 0.41))
        for (time, stage) in script { lens.apply(stage, at: start.addingTimeInterval(time)) }
        if name == "install-queued" {
            lens.apply(.waitingForIOS, at: start.addingTimeInterval(18))
            showLensSession(lens)
            return
        }
        var facts = InstallDiagnosis.Facts(moment: .refused, signingTeam: "AAAAAAAAAA", kind: .adHoc, developerModeOn: true,
                                           freeBytes: 20_000_000_000, appBytes: total, iOS: UIDevice.current.systemVersion)
        switch name {
        case "install-fail-team": facts.installedTeam = "BBBBBBBBBB"; facts.replacing = true
        case "install-fail-device": facts.deviceIncluded = false
        case "install-fail-revoked": facts.revoked = true
        case "install-fail-slow": facts.moment = .tooLong; facts.stillInstalling = true
        case "install-fail-hidden": facts.copyMayBeHidden = true; facts.developerModeOn = false; facts.appName = "Earn to Die 2"
        default: break
        }
        let verdict = InstallDiagnosis.verdict(facts)
        lens.apply(.failed(InstallFailure(title: verdict.title, reason: verdict.reason, action: verdict.action,
                                          log: "lens \(name)\n" + InstallDiagnosis.logLines(verdict).joined(separator: "\n"))),
                   at: start.addingTimeInterval(19))
        showLensSession(lens)
    }
}
#endif
