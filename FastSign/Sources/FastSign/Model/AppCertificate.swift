import Foundation

/// Which certificate signs an app: the one picked for it in Customise, else whichever one Library uses. A picked one
/// that is gone, revoked or ended can't sign anything, so the app follows Library until it's back or another is picked.
extension AppModel {
    func pickedCertificate(_ options: SignOptions) -> Certificate? {
        guard let id = options.certificateID else { return nil }
        return certificates.first { $0.id == id && CertificateFan.usable($0) }
    }

    func certificate(for options: SignOptions) -> Certificate? { pickedCertificate(options) ?? activeCertificate }

    func certificate(for app: InstalledApp) -> Certificate? { certificate(for: choices(for: app)) }

    func canSign(_ app: InstalledApp) -> Bool { certificate(for: app).map(CertificateFan.usable) ?? false }

    /// The remembered choices for an installed app. One under the certificate's own ID has no saved choices of its own:
    /// its certificate is the one picked for the app it is.
    func choices(for app: InstalledApp) -> SignOptions {
        var options = customisation(for: app.installedBundleID)
        if app.options?.certificateApp != nil { options.certificateID = customisation(for: app.originalBundleID).certificateID }
        return options
    }

    /// The remembered choices ask for something other than what `signed` put on the phone. A certificate only counts
    /// when one was picked for the app: following Library never asks for an app to be signed again.
    func differs(_ remembered: SignOptions, from signed: SignOptions, on app: InstalledApp) -> Bool {
        if let picked = pickedCertificate(remembered), picked.id != signer(for: app).key { return true }
        var remembered = remembered, signed = signed
        remembered.certificateID = nil
        signed.certificateID = nil
        return remembered != signed
    }

    /// The type, or the profile's name when another certificate has the same holder and type: two profiles for one
    /// certificate look the same without it.
    func certificateLabel(_ c: Certificate) -> String {
        let twins = certificates.filter { $0.id != c.id && Pass.holder($0) == Pass.holder(c) && $0.kind == c.kind }
        guard !twins.isEmpty, let name = c.profileName, !name.isEmpty else { return c.kind.title }
        return twins.contains { $0.profileName == name } ? "\(name), \(c.applicationIdentifier)" : name
    }
}
