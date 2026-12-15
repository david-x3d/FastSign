#if DEBUG
import SwiftUI

/// DEBUG lenses for the install failure screens and pre-install warnings. Nothing is
/// signed or installed. Each uses YouTube's Best Pick when the feed has it.
///   `-FSLens install-fail-team`     refused: another developer's copy is installed
///   `-FSLens install-fail-device`   refused: this iPhone isn't in the profile
///   `-FSLens install-fail-revoked`  refused: the certificate was revoked
///   `-FSLens install-fail-unknown`  refused with nothing known (lists Apple's agreement)
///   `-FSLens install-warn-team`     the app page with the "delete the old copy first" warning before Get
///   `-FSLens background-progress`   the install screen signing, with the "you can leave" line; a real continued
///                                   processing task mirrors the fake progress, so leaving shows iOS's own UI
extension AppModel {
    func openInstallDiagnosisLens(_ name: String) async {
        showOnboarding = false
        var build: CatalogueBuild?
        for _ in 0..<200 {
            build = catalogue.picks.first { $0.bundleID.caseInsensitiveCompare("com.google.ios.youtube") == .orderedSame }
                ?? catalogue.picks.first
            if build != nil, catalogue.fullyLoaded { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let build else { return }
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
        let s = InstallSession(request: request, isFirstInstall: false, startedAt: start)
        var script: [(Double, InstallStage)] = [(0, .queued)]
        script += (0...10).map { (4.6 * Double($0) / 10, .downloading(received: total * Int64($0) / 10, total: total)) }
        script += [(4.6, .preparing), (5.9, .signing(fraction: 0))]

        if name == "background-progress" {
            for (t, stage) in script { s.apply(stage, at: start.addingTimeInterval(t)) }
            s.forceLeaveHint = true
            showLensSession(s)
            // Mirror the fake signing into a real continued task, so leaving FastSign shows iOS's progress.
            let work = BackgroundWork(title: request.title, hasDownload: true) { line in FSLog.engine.notice("lens: \(line, privacy: .public)") }
            work.start()
            work.update(.downloading(received: total, total: total))
            work.update(.preparing)
            for i in 0...40 {
                guard session === s else { work.end(success: false); return }
                let stage = InstallStage.signing(fraction: Double(i) / 40)
                s.receive(stage)
                work.update(stage)
                try? await Task.sleep(for: .seconds(1))
            }
            s.receive(.verifying)
            work.end(success: true)
            return
        }

        script += [(7.4, .signing(fraction: 0.6)), (9.7, .verifying), (9.9, .openingPrompt), (10.0, .waitingForApproval),
                   (14.2, .installing(fraction: 0)), (17.4, .installing(fraction: 0.62))]
        for (t, stage) in script { s.apply(stage, at: start.addingTimeInterval(t)) }
        var facts = InstallDiagnosis.Facts(moment: .refused, signingTeam: "AAAAAAAAAA", kind: .adHoc, developerModeOn: true,
                                           freeBytes: 20_000_000_000, appBytes: total, iOS: UIDevice.current.systemVersion)
        switch name {
        case "install-fail-team": facts.installedTeam = "BBBBBBBBBB"; facts.replacing = true
        case "install-fail-device": facts.deviceIncluded = false
        case "install-fail-revoked": facts.revoked = true
        default: break
        }
        let v = InstallDiagnosis.verdict(facts)
        s.apply(.failed(InstallFailure(title: v.title, reason: v.reason, action: v.action,
                                       log: "lens \(name)\n" + InstallDiagnosis.logLines(v).joined(separator: "\n"))),
                at: start.addingTimeInterval(19))
        showLensSession(s)
    }
}
#endif
