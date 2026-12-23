import UIKit

/// The early access note: FastSign is still being built, where to say so, and Beta updates. New copies read it on the
/// welcome screen; copies already set up get it once as a sheet.
extension AppModel {
    /// FastSign's own Discord. The invite never expires.
    static let discordURL = URL(string: "https://discord.gg/nGcyEWYf3Z")!
    private static let earlyAccessKey = "hasSeenEarlyAccessWelcome"

    var hasSeenEarlyAccess: Bool { UserDefaults.standard.bool(forKey: Self.earlyAccessKey) }

    func markEarlyAccessSeen() { UserDefaults.standard.set(true, forKey: Self.earlyAccessKey) }

    /// Still to be shown as a sheet. A copy the welcome screen is for (or is waiting on pre-loaded certificates to
    /// decide) reads it there instead.
    var earlyAccessDue: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "FSLens") != nil || defaults.bool(forKey: "FSSelfUpdateAuto") { return false }
        #endif
        return !hasSeenEarlyAccess && !showOnboarding && !(certificates.isEmpty && !prefs.skippedCertificate)
    }

    /// Shows the note when nothing else is up. Otherwise it waits for the next time FastSign is opened.
    func offerEarlyAccess() {
        guard earlyAccessDue, nothingUp else { return }
        showEarlyAccess = true
    }

    /// The one-time offer of Faster signing, when nothing else is up and FastSign is really on screen: iOS also starts
    /// it in the background. Otherwise it waits for the next time FastSign is opened.
    func offerFasterSigning() {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "FSLens") != nil || defaults.bool(forKey: "FSSelfUpdateAuto") { return }
        #endif
        guard !showOnboarding, !earlyAccessDue, nothingUp, UIApplication.shared.applicationState == .active,
              WindowInsets.window?.rootViewController?.presentedViewController == nil, FasterSigningOffer().take() else { return }
        fasterSigningOffer = FasterSigningOffer.words(updated: updatedLine)
        updatedLine = nil
    }

    private var nothingUp: Bool {
        !showEarlyAccess && fasterSigningOffer == nil && !showInstallSheet && session == nil && !showCertificateSheet && inbound == nil
            && sourceLink == nil && librarySheet == nil && interruptedNotice == nil && importError == nil && certificateIDError == nil
            && selfUpdate.notice == nil && selfUpdate.prompt == nil
    }

    /// Turning Beta updates on in the note asks for the beta straight away.
    func earlyAccessClosed() {
        markEarlyAccessSeen()
        if selfUpdate.wantsBeta { Task { await launchSelfUpdateCheck() } }
    }
}
