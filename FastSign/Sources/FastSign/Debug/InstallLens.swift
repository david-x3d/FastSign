#if DEBUG
import SwiftUI

/// DEBUG lenses for the install screen, its failure screens and pre-install warnings. Nothing is signed or
/// installed. Each uses a real catalogue build: YouTube's Best Pick when the feed has it.
///   `-FSLens install-<state>`       the install screen frozen at download, sign, wait, installing, fail or done
///   `-FSLens install-play`          the same script in real time from the start, to watch the morphs
///   `-FSLens install-fail-team`     refused: another developer's copy is installed
///   `-FSLens install-fail-device`   refused: this iPhone isn't in the profile
///   `-FSLens install-fail-revoked`  refused: the certificate was revoked
///   `-FSLens install-fail-unknown`  refused with nothing known (lists Apple's agreement)
///   `-FSLens install-warn-team`     the app page with the "delete the old copy first" warning before Get
///   `-FSLens background-progress`   the install screen signing, with the "you can leave" line; a real continued
///                                   processing task mirrors the fake progress, so leaving shows iOS's own UI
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
        let frozen = InstallSession(request: request, isFirstInstall: true, startedAt: start)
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
        let live = InstallSession(request: request, isFirstInstall: true)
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
        let start = Date().addingTimeInterval(-20)
        let lens = InstallSession(request: request, isFirstInstall: false, startedAt: start)
        var script = Self.lensScriptToSigning(total: total)

        if name == "background-progress" {
            for (time, stage) in script { lens.apply(stage, at: start.addingTimeInterval(time)) }
            lens.forceLeaveHint = true
            showLensSession(lens)
            // Mirror the fake signing into a real continued task, so leaving FastSign shows iOS's progress.
            let work = BackgroundWork(title: request.title, hasDownload: true) { line in
                FSLog.engine.notice("lens: \(line, privacy: .public)")
            }
            work.start()
            work.update(.downloading(received: total, total: total))
            work.update(.preparing)
            for step in 0...40 {
                guard session === lens else { work.end(success: false); return }
                let stage = InstallStage.signing(fraction: Double(step) / 40)
                lens.receive(stage)
                work.update(stage)
                try? await Task.sleep(for: .seconds(1))
            }
            lens.receive(.verifying)
            work.end(success: true)
            return
        }

        script += [(7.4, .signing(fraction: 0.6)), (9.7, .verifying), (9.9, .openingPrompt), (10.0, .waitingForApproval),
                   (14.2, .installing(fraction: 0)), (17.4, .installing(fraction: 0.62))]
        for (time, stage) in script { lens.apply(stage, at: start.addingTimeInterval(time)) }
        var facts = InstallDiagnosis.Facts(moment: .refused, signingTeam: "AAAAAAAAAA", kind: .adHoc, developerModeOn: true,
                                           freeBytes: 20_000_000_000, appBytes: total, iOS: UIDevice.current.systemVersion)
        switch name {
        case "install-fail-team": facts.installedTeam = "BBBBBBBBBB"; facts.replacing = true
        case "install-fail-device": facts.deviceIncluded = false
        case "install-fail-revoked": facts.revoked = true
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
