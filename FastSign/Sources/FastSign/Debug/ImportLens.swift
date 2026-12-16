#if DEBUG
import Foundation

/// DEBUG lens: `-FSLens import-<state>` shows an imported IPA's app page without the Files picker, pushed on
/// Library. A fake inspection with FastSign's own icon stands in for the file, and the certificate and library are
/// fake and in memory only (AppModel.lensFixture), so Get never installs anything.
/// States: loading (the skeleton, never filling in), ready, no-certificate, encrypted, after-install (Open).
extension AppModel {
    func openImportLens(_ name: String) async {
        showOnboarding = false
        tab = .library
        let state = String(name.dropFirst("import-".count))
        let encrypted = state == "encrypted"
        let inspection = AppInspection(name: "WQ Files", bundleID: "dev.lens.wqfiles", version: "0.9.72", build: "972",
                                       minimumOS: "15.0", sizeBytes: 4_012_000, encrypted: encrypted,
                                       injectedLibraries: [], extensions: [], iconPNG: SelfUpdateLive.iconPNG,
                                       encryptedParts: encrypted ? ["WQFiles"] : [])
        let cert = LensFixture.certificate(id: "lens-import", kind: .adHoc, days: 212)

        var library: [InstalledApp] = []
        if state == "after-install" {
            library = [InstalledApp(installedBundleID: inspection.bundleID, originalBundleID: inspection.bundleID,
                                    name: inspection.name, version: inspection.version, sizeBytes: inspection.sizeBytes,
                                    iconPNG: inspection.iconPNG, teamID: cert.teamID, secondCopy: false,
                                    installedAt: .now, certificateID: cert.id, signerName: Pass.holder(cert),
                                    signerExpires: cert.expires, options: SignOptions())]
            installedBundles.insert(inspection.bundleID)
        }
        let noCertificate = state == "no-certificate"
        applyLibraryFixture(certificates: noCertificate ? [] : [cert], active: noCertificate ? nil : cert, library: library)

        // The engine reads the phone's real certificate, so the lens says what each state's checks come to.
        switch state {
        case "no-certificate":
            installWarnLens = [PreflightCheck(id: "cert.none", label: "Certificate", value: "None", level: .blocker,
                                              detail: "There's no certificate to sign with. Add one in Library.")]
        case "encrypted":
            var detail: String?
            if case .refuse(_, _, _, let preflight) = EncryptedPolicy.decide(encryptedParts: inspection.encryptedParts ?? []) {
                detail = preflight
            }
            installWarnLens = [PreflightCheck(id: "app.encrypted", label: "Encryption", value: "Encrypted",
                                              level: .blocker, detail: detail)]
        default:
            installWarnLens = []
        }

        let key = "lens-import"
        imports[key] = state == "loading" ? .reading
            : .ready(ImportedApp(local: ImportedIPA.root.appendingPathComponent("lens/WQFiles.ipa"), inspection: inspection))
        libraryPath.append(AppRoute(groupKey: inspection.bundleID.lowercased(), local: key))
    }
}
#endif
