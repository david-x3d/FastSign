import SwiftUI
import UIKit

/// The Customise editor's working copy. One editor for both intents:
/// Customise keeps the bundle ID (installs over the same app, Get stays Get); Install a Copy changes it (Get a Copy).
struct CustomiseDraft: Equatable {
    var originalID: String
    var originalName: String
    var originalVersion: String
    var name: String
    var bundleID: String
    var version: String
    var iconID: String?
    /// The switches under More options; its bundleID, displayName, version and iconID are ignored (the fields above win).
    var options: SignOptions
    /// The name the copy was given, so turning the copy off puts the original name back only if it wasn't edited.
    var suggestedCopyName: String?

    var isCopy: Bool { bundleID.trimmed.caseInsensitiveCompare(originalID) != .orderedSame }

    init(originalID: String, originalName: String, originalVersion: String, remembered: SignOptions) {
        self.originalID = originalID
        self.originalName = originalName
        self.originalVersion = originalVersion
        name = remembered.displayName ?? originalName
        bundleID = remembered.bundleID ?? originalID
        version = remembered.version ?? originalVersion
        iconID = remembered.iconID
        options = remembered
    }

    /// What gets remembered and signed. Untouched fields stay nil, so the app's own values pass through.
    func signOptions() -> SignOptions {
        var o = options
        let n = name.trimmed, v = version.trimmed
        o.displayName = n.isEmpty || n == originalName ? nil : n
        o.version = v.isEmpty || v == originalVersion ? nil : v
        o.iconID = iconID
        o.bundleID = isCopy ? bundleID.trimmed : nil
        o.secondCopy = isCopy
        o.expectedSHA256 = nil
        if isCopy { o.notifications = false } else { o.keepURLSchemes = true }   // I9, I4
        return o
    }

    enum BundleIDProblem: Equatable { case characters, fastSign, taken }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Why the Notifications row can't be switched on, in priority order.
enum NotificationBlock: Equatable {
    case changedBundleID, development, noPush

    var title: String {
        switch self {
        case .changedBundleID: "Notifications don't work with a changed bundle ID."
        case .development: "Development certificates can't get notifications."
        case .noPush: "This certificate doesn't include notifications."
        }
    }

    var message: String {
        switch self {
        case .changedBundleID: "Notifications only reach an app under its original bundle ID. Change it back to turn them on."
        case .development: "Use an ad hoc certificate to get notifications."
        case .noPush: "Its profile has no push entitlement, so notifications can't reach this app."
        }
    }
}

extension AppModel {
    // MARK: Remembered customisations

    /// The customisation for the app installed as `installedID` (the original's bundle ID for Customise, a copy's own
    /// for a copy). Entries an older build wrote for a copy under the original's key don't count as customisation
    /// of the original.
    func customisation(for installedID: String) -> SignOptions {
        var o = rememberedOptions(for: installedID)
        if let id = o.bundleID, id.caseInsensitiveCompare(installedID) != .orderedSame {
            o.bundleID = nil
            o.secondCopy = false
            o.displayName = nil
        }
        return o
    }

    func isCustomised(_ originalID: String) -> Bool { customisation(for: originalID).isCustomised }

    func saveCustomisation(_ options: SignOptions, for installedID: String) {
        var o = options
        o.expectedSHA256 = nil
        let old = prefs.options[installedID.lowercased()]?.iconID
        updatePrefs { p in
            if o.isCustomised { p.options[installedID.lowercased()] = o } else { p.options[installedID.lowercased()] = nil }
        }
        if let old, old != o.iconID { deleteIconIfUnused(old) }
    }

    /// Reset to Original: the app installs as it came on the next Get.
    func resetCustomisation(_ originalID: String) {
        saveCustomisation(SignOptions(), for: originalID)
    }

    /// Cancel in the editor: an icon picked there and saved nowhere goes.
    func discardIcon(_ id: String?) {
        guard let id else { return }
        deleteIconIfUnused(id)
    }

    private func deleteIconIfUnused(_ id: String) {
        guard !prefs.options.values.contains(where: { $0.iconID == id }),
              !library.contains(where: { $0.iconID == id }) else { return }
        #if DEBUG
        if lensFixture { return }
        #endif
        try? FileManager.default.removeItem(at: CustomIcon.folder(id))
    }

    // MARK: Install a Copy

    /// I4: "YouTube 2" as "<id>.2", or the next free number. A copy remembered but never installed comes back
    /// with its settings.
    func newCopy(of originalID: String, name: String) -> (bundleID: String, name: String, remembered: SignOptions?) {
        var taken = Set(library.map { $0.installedBundleID.lowercased() })
        if let own = Bundle.main.bundleIdentifier { taken.insert(own.lowercased()) }
        taken.insert(originalID.lowercased())
        for _ in 0..<20 {
            let c = CopyNaming.next(bundleID: originalID, name: name, taken: taken)
            if c.bundleID.caseInsensitiveCompare(originalID) != .orderedSame, !engineHasApp(c.bundleID) {
                let pending = prefs.options[c.bundleID.lowercased()]
                return (c.bundleID, pending?.displayName ?? c.name, pending)
            }
            taken.insert(c.bundleID.lowercased())
        }
        return (originalID + ".copy", name + " 2", nil)
    }

    private func engineHasApp(_ id: String) -> Bool {
        #if DEBUG
        if lensFixture { return false }
        #endif
        return engine.isInstalled(bundleID: id)
    }

    func bundleIDProblem(_ draft: CustomiseDraft) -> CustomiseDraft.BundleIDProblem? {
        let id = draft.bundleID.trimmed
        guard CustomiseRules.isValidBundleID(id) else { return .characters }
        if let own = Bundle.main.bundleIdentifier, id.caseInsensitiveCompare(own) == .orderedSame { return .fastSign }
        if draft.isCopy, library.contains(where: { $0.installedBundleID.caseInsensitiveCompare(id) == .orderedSame }) {
            return .taken
        }
        return nil
    }

    func notificationBlock(_ draft: CustomiseDraft) -> NotificationBlock? {
        if draft.isCopy { return .changedBundleID }
        guard let cert = activeCertificate else { return nil }
        if cert.kind == .development { return .development }
        if !cert.grantedEntitlements.contains("aps-environment") { return .noPush }
        return nil
    }

    /// Explicit App ID profiles cover one app, so the planner removes every extension.
    var certificateKeepsExtensions: Bool {
        activeCertificate.map { $0.applicationIdentifier.hasSuffix("*") } ?? true
    }

    /// Done or Get in the editor: remember the draft under the bundle ID it installs as. A copy's settings live
    /// under its own ID and leave the original's customisation alone.
    @discardableResult
    func commit(_ draft: CustomiseDraft) -> SignOptions {
        let o = draft.signOptions()
        saveCustomisation(o, for: draft.isCopy ? draft.bundleID.trimmed : draft.originalID)
        return o
    }

    /// Get / Get a Copy from the editor.
    func get(_ build: CatalogueBuild, draft: CustomiseDraft) {
        let o = commit(draft)
        start(request(for: build, options: o))
    }

    /// The installed copy was signed with different choices than the ones remembered now: Get re-signs it.
    func needsReapply(_ originalID: String) -> Bool {
        guard let r = record(for: originalID) else { return false }
        var now = customisation(for: originalID)
        now.expectedSHA256 = nil
        var then = r.options ?? SignOptions()
        then.expectedSHA256 = nil
        return now != then
    }

    /// A 180 px preview of a saved icon, for the editor, the page and Library.
    static func iconPreview(_ id: String?) -> Data? {
        guard let id else { return nil }
        return try? Data(contentsOf: CustomIcon.folder(id).appendingPathComponent(CustomIcon.preview))
    }
}

/// Writes a picked image as the loose PNGs CustomIcon lists (square, opaque, centre-cropped). Off the main actor.
enum CustomIconWriter {
    enum Failure: Error { case unreadable, couldNotSave }

    static func save(_ data: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data), let cg = image.cgImage ?? image.preparingForDisplay()?.cgImage else {
                throw Failure.unreadable
            }
            let id = UUID().uuidString.lowercased()
            let folder = CustomIcon.folder(id)
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw Failure.couldNotSave }
            let source = UIImage(cgImage: cg, scale: 1, orientation: image.imageOrientation)
            for (name, px) in CustomIcon.files.map({ ($0.name, $0.pixels) }) + [(CustomIcon.preview, 180)] {
                guard let png = render(source, pixels: px) else { throw Failure.couldNotSave }
                do { try png.write(to: folder.appendingPathComponent(name), options: .atomic) } catch { throw Failure.couldNotSave }
            }
            return id
        }.value
    }

    /// Aspect-fill into a square, black behind (iOS shows transparency as black anyway), no alpha channel.
    static func render(_ image: UIImage, pixels: Int) -> Data? {
        let side = CGFloat(pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = max(side / size.width, side / size.height)
        let w = size.width * scale, h = size.height * scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            image.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
    }
}

#if DEBUG
/// DEBUG lenses: `-FSLens customise` (the editor in place on YouTube's page), `customise-more` (More options
/// open), `customise-copy` (Install a Copy: two tiles, Get a Copy), `customise-notifs-off` (a copy with More options
/// open, so Notifications is greyed out). A fake ad hoc certificate with push, in memory only: nothing installs or
/// saves while a lens runs. `-FSLensApp <bundle ID>` picks another app.
extension AppModel {
    func openCustomiseLens(_ name: String) async {
        showOnboarding = false
        tab = .browse
        for _ in 0..<300 where !catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        let team = "QX7M2K4L9A"
        let cert = Certificate(id: "lens-customise", name: "Apple Distribution: Alex Morgan (\(team))", teamID: team,
                               teamName: "Alex Morgan", kind: .adHoc, applicationIdentifier: "\(team).*",
                               expires: Date.now.addingTimeInterval(212 * 86_400), deviceCount: 3, includesThisDevice: true,
                               grantedEntitlements: ["aps-environment", "com.apple.security.application-groups"],
                               appGroups: (1...5).map { "group.lens\($0)" }, revoked: false, checkedAt: .now)
        applyLibraryFixture(certificates: [cert], active: cert, library: [])
        let wanted = UserDefaults.standard.string(forKey: "FSLensApp") ?? "com.google.ios.youtube"
        guard let group = catalogue.group(for: wanted) ?? catalogue.picks.first.flatMap({ catalogue.group(for: $0.bundleID) }) else { return }
        customiseLens = name
        browsePath.append(AppRoute(groupKey: group.id))
    }
}
#endif
