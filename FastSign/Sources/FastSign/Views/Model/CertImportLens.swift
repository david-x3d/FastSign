#if DEBUG
import Foundation

/// DEBUG lens: `-FSLens cert-<state>` opens Add Certificate over a fake Library at one state, with fake
/// certificates and a scripted engine. Nothing reads files, calls the engine or touches the real certificate store;
/// landing a lens certificate only changes the in-memory fixture (AppModel.landLens).
///
/// States: empty (E2: the pass in its sleeve; Choose Files or Paste It both print the ad hoc pass), checking,
/// checking-folder (a picked folder), checking-link (a pasted link), linkbad (Paste It found no link), choose, p12only, profileonly, password, wrongpw (type 1234 to unlock), mismatch,
/// wrongdevice (with a fake iPhone ID), wrongdevice-noid (ID unknown), revoked, expired, appstore, notcert, nokey,
/// zippw, minted (plays the print, then Done lands it on the stack).
extension AppModel {
    func openCertificateLens(_ name: String) async {
        await openLibraryLens("library-full")
        let old = CertLensData.certificate(CertLensData.development)
        applyLibraryFixture(certificates: [old], active: old, library: library)
        importLens = CertLensData.flow(String(name.dropFirst("cert-".count)))
        try? await Task.sleep(for: .milliseconds(300))
        showCertificateSheet = true
    }
}

@MainActor
enum CertLensData {
    static let team = "QX7M2K4L9A"

    static let adHoc = CertificateCandidate(
        id: "lens-adhoc", name: "Alex Morgan", commonName: "iPhone Distribution: Alex Morgan (\(team))", teamID: team,
        teamName: "Alex Morgan", kind: .adHoc, expires: days(212), deviceCount: 3, includesThisDevice: true,
        revoked: false, p12File: "alex-morgan/dist.p12", profileFile: "alex-morgan/adhoc.mobileprovision",
        profileName: "Alex Morgan Ad Hoc", recommended: true, blocker: nil)

    static let development = CertificateCandidate(
        id: "lens-dev", name: "Alex Morgan", commonName: "iPhone Developer: Alex Morgan (\(team))", teamID: team,
        teamName: "Alex Morgan", kind: .development, expires: days(41), deviceCount: 3, includesThisDevice: true,
        revoked: false, p12File: "alex-morgan/dev.p12", profileFile: "alex-morgan/dev.mobileprovision",
        profileName: "Alex Morgan Development", recommended: false, blocker: nil)

    static func days(_ n: Int) -> Date { Date.now.addingTimeInterval(Double(n) * 86_400 + 3_600) }

    static func certificate(_ c: CertificateCandidate) -> Certificate {
        var cert = c.passCertificate
        cert.applicationIdentifier = "\(team).*"
        cert.checkedAt = .now
        return cert
    }

    static let zipFound = CertificateImportFound(p12: "alex-morgan/dist.p12", profile: "alex-morgan/adhoc.mobileprovision",
                                                 password: .file, p12Count: 1, profileCount: 1)

    static func problem(_ k: CertificateImportProblem.Kind, file: String? = nil, date: Date? = nil,
                        found: CertificateImportFound = zipFound, canSkip: Bool = false,
                        detail: Copy.Detail = .init()) -> CertificateImportProblem {
        Copy.problem(k, file: file, date: date, found: found, canSkip: canSkip, detail: detail)
    }

    static func ready(_ c: CertificateCandidate, notes: [CertificateImportNote] = []) -> CertificateImportResult {
        .ready(certificate(c), CertificateImportReport(outcome: .added, notes: notes, alternatives: [], found: zipFound))
    }

    static func flow(_ state: String) -> CertImportFlow {
        let flow = CertImportFlow()
        flow.lensUDID = .some("00008150-0000000000000000")
        let zip = ["alex-morgan.zip"]
        let p12Found = CertificateImportFound(p12: "alex-morgan.p12", p12Count: 1)
        let profileFound = CertificateImportFound(profile: "alex-morgan.mobileprovision", profileCount: 1)
        let lockedFound = CertificateImportFound(p12: "alex-morgan/dist.p12", profile: "alex-morgan/adhoc.mobileprovision",
                                                 p12Count: 1, profileCount: 1)

        var opening: CertificateImportResult = ready(adHoc)
        switch state {
        case "empty":
            flow.setLens(files: [], phase: .empty)
        case "checking":
            flow.setLens(files: zip, phase: .checking)
        case "checking-folder":
            flow.setLens(files: ["alex-morgan/", "password.txt"], phase: .checking)
        case "checking-link":
            flow.setLens(files: [], links: [URL(string: "fastsign://import-certificate?p12=AA&mobileprovision=AA")!], phase: .checking)
        case "linkbad":
            let p = problem(.linkInvalid, found: .init())
            opening = .problem(p)
            flow.setLens(files: [], phase: .problem(p))
        case "choose":
            flow.setLens(files: zip, phase: .choosing([development, adHoc], zipFound))
        case "p12only":
            let p = problem(.needsProfile, file: "alex-morgan.p12", found: p12Found)
            opening = .problem(p)
            flow.setLens(files: ["alex-morgan.p12"], phase: .problem(p))
        case "profileonly":
            let p = problem(.needsP12, file: "alex-morgan.mobileprovision", found: profileFound)
            opening = .problem(p)
            flow.setLens(files: ["alex-morgan.mobileprovision"], phase: .problem(p))
        case "password":
            flow.setLens(files: zip, phase: .problem(problem(.needsPassword, file: "alex-morgan/dist.p12", found: lockedFound)),
                         asked: true)
        case "password-skip":
            flow.setLens(files: zip, phase: .problem(problem(.needsPassword, file: "alex-morgan/dist.p12", found: lockedFound,
                                                             canSkip: true)), asked: true)
        case "wrongpw":
            flow.setLens(files: zip, phase: .problem(problem(.wrongPassword, file: "alex-morgan/dist.p12", found: lockedFound)),
                         password: "hunter22", asked: true)
        case "mismatch":
            let found = CertificateImportFound(p12: "alex-morgan.p12", profile: "old-profile.mobileprovision",
                                               p12Count: 1, profileCount: 1)
            let p = problem(.mismatch, file: "old-profile.mobileprovision", found: found)
            opening = .problem(p)
            flow.setLens(files: ["alex-morgan.p12", "old-profile.mobileprovision"], phase: .problem(p))
        case "wrongdevice", "wrongdevice-noid":
            if state == "wrongdevice-noid" { flow.lensUDID = .some(nil) }
            let p = problem(.deviceNotIncluded, file: "alex-morgan/adhoc.mobileprovision", detail: .init(deviceCount: 3))
            opening = .problem(p)
            flow.setLens(files: zip, phase: .problem(p))
        case "revoked":
            let p = problem(.revoked, file: "alex-morgan/dist.p12", date: days(-3))
            opening = .problem(p)
            flow.setLens(files: zip, phase: .problem(p))
        case "expired":
            let p = problem(.certificateExpired, file: "alex-morgan/dist.p12", date: days(-12))
            opening = .problem(p)
            flow.setLens(files: zip, phase: .problem(p))
        case "appstore":
            let p = problem(.appStoreProfile, file: "alex-morgan/appstore.mobileprovision")
            opening = .problem(p)
            flow.setLens(files: zip, phase: .problem(p))
        case "notcert":
            let p = problem(.notACertificate, file: "holiday-photos.zip", found: .init())
            opening = .problem(p)
            flow.setLens(files: ["holiday-photos.zip"], phase: .problem(p))
        case "nokey":
            let p = problem(.certificateWithoutKey, file: "alex-morgan.cer", found: .init(p12: "alex-morgan.cer"))
            opening = .problem(p)
            flow.setLens(files: ["alex-morgan.cer"], phase: .problem(p))
        case "zippw":
            let p = problem(.encryptedZip, file: "alex-morgan.zip", found: .init())
            opening = .problem(p)
            flow.setLens(files: zip, phase: .problem(p))
        case "minted":
            flow.setLens(files: zip, phase: .checking)
            flow.lensAutoRun = true
        default:
            flow.setLens(files: [], phase: .empty)
        }

        // The scripted engine: a choice or the password 1234 prints the ad hoc pass; anything else answers again
        // with the state the lens opened on. cert-checking never answers.
        let answer = opening
        let wait: Duration = state.hasPrefix("checking") ? .seconds(3_600) : .milliseconds(1_400)
        flow.importer = { request in
            try? await Task.sleep(for: wait)
            if request.choice == development.id { return ready(development) }
            if request.choice != nil { return ready(adHoc) }
            if let pw = request.password, !pw.isEmpty {
                return pw == "1234" ? ready(adHoc)
                    : .problem(problem(.wrongPassword, file: "alex-morgan/dist.p12", found: lockedFound))
            }
            return answer
        }
        return flow
    }
}
#endif
