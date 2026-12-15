import Foundation
import UIKit

/// A fake engine for UI development: plausible stages with real-feeling timings, no signing.
/// Used only until the engine branch's EngineFactory returns the real one.
@MainActor
final class PreviewEngine: SigningEngine {
    private(set) var certificates: [Certificate] = []
    private(set) var activeCertificate: Certificate?
    private var current: Task<Void, Never>?
    private var installCount = 0

    init() {
        certificates = Disk.load([Certificate].self, "preview-certificates.json") ?? []
        activeCertificate = certificates.first
    }

    private func persist() {
        Disk.save(certificates, "preview-certificates.json")
    }

    func importCertificate(files: [URL], password: String?) async throws -> Certificate {
        try await Task.sleep(for: .milliseconds(600))
        let names = files.map { $0.lastPathComponent.lowercased() }
        let hasZip = names.contains { $0.hasSuffix(".zip") }
        let hasP12 = names.contains { $0.hasSuffix(".p12") || $0.hasSuffix(".pfx") }
        let hasProfile = names.contains { $0.hasSuffix(".mobileprovision") }
        if !hasZip && !(hasP12 && hasProfile) {
            throw CertificateImportError.missingFiles(hasP12 ? "Add the .mobileprovision file too." : "Add the .p12 file too.")
        }
        if hasP12 && password == nil { throw CertificateImportError.needsPassword }
        if password == "wrong" { throw CertificateImportError.wrongPassword }
        let cert = Certificate(
            id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            name: "iPhone Distribution: Preview Developer (A1B2C3D4E5)",
            teamID: "A1B2C3D4E5", teamName: "Preview Developer",
            kind: .adHoc, applicationIdentifier: "A1B2C3D4E5.*",
            expires: Calendar.current.date(byAdding: .day, value: 84, to: .now)!,
            deviceCount: 1, includesThisDevice: true,
            grantedEntitlements: ["application-identifier", "get-task-allow", "keychain-access-groups",
                                  "com.apple.security.application-groups"],
            appGroups: ["group.preview.1"], revoked: nil, checkedAt: nil)
        certificates.append(cert)
        if activeCertificate == nil { activeCertificate = cert }
        persist()
        return cert
    }

    func setActive(_ certificate: Certificate) { activeCertificate = certificate }

    func remove(_ certificate: Certificate) {
        certificates.removeAll { $0.id == certificate.id }
        if activeCertificate?.id == certificate.id { activeCertificate = certificates.first }
        persist()
    }

    func checkRevocation(_ certificate: Certificate) async -> Certificate {
        try? await Task.sleep(for: .milliseconds(900))
        var c = certificate
        c.revoked = false
        c.checkedAt = .now
        if let i = certificates.firstIndex(where: { $0.id == c.id }) { certificates[i] = c }
        if activeCertificate?.id == c.id { activeCertificate = c }
        persist()
        return c
    }

    func importIPA(_ url: URL) async throws -> (local: URL, inspection: AppInspection) {
        try await Task.sleep(for: .milliseconds(500))
        let local = URL.temporaryDirectory.appending(path: url.lastPathComponent)
        return (local, try await inspect(local))
    }

    func inspect(_ localIPA: URL) async throws -> AppInspection {
        let stem = localIPA.deletingPathExtension().lastPathComponent
        let name = stem.split(whereSeparator: { $0 == "_" || $0 == " " || $0 == "-" }).first.map(String.init) ?? "App"
        return AppInspection(name: name, bundleID: "com.example.\(name.lowercased())", version: "389.0.0", build: "1",
                             minimumOS: "16.0", sizeBytes: 301_000_000, encrypted: false,
                             injectedLibraries: ["Rocket.dylib", "CydiaSubstrate.framework"],
                             extensions: ["ShareExtension.appex", "NotificationService.appex"], iconPNG: nil)
    }

    func preflight(_ inspection: AppInspection?, sizeBytes: Int64?, minimumOS: String?, bundleID: String) async -> [PreflightCheck] {
        try? await Task.sleep(for: .milliseconds(150))
        let ios = UIDevice.current.systemVersion
        var checks: [PreflightCheck] = []
        if let c = activeCertificate {
            let days = max(0, Calendar.current.dateComponents([.day], from: .now, to: c.expires).day ?? 0)
            checks.append(.init(id: "cert.expiry", label: "Certificate", value: "\(days) days", level: days < 7 ? .warning : .ok,
                                detail: days < 7 ? "It runs out soon. Apps stop opening when it does." : nil))
        } else {
            checks.append(.init(id: "cert.missing", label: "Certificate", value: "None", level: .blocker,
                                detail: "Add your certificate in Library first."))
        }
        let minOS = inspection?.minimumOS ?? minimumOS
        if let minOS, VersionOrder.newer(minOS, than: ios) {
            checks.append(.init(id: "device.ios", label: "This iPhone", value: "iOS \(ios)", level: .blocker,
                                detail: "This build needs iOS \(minOS) or later."))
        } else {
            checks.append(.init(id: "device.ios", label: "This iPhone", value: "iOS \(ios)", level: .ok, detail: nil))
        }
        let free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 40_000_000_000
        let needed = (inspection?.sizeBytes ?? sizeBytes ?? 0) * 2
        checks.append(.init(id: "device.space", label: "Free space", value: Fmt.size(free), level: free > needed ? .ok : .blocker,
                            detail: free > needed ? nil : "Free up \(Fmt.size(needed - free)) first."))
        if inspection?.blockedByEncryption == true {
            checks.append(.init(id: "app.encrypted", label: "Encrypted", value: "Yes", level: .blocker,
                                detail: "This is an App Store copy. It has to be decrypted before it can be installed."))
        }
        return checks
    }

    func install(_ source: AppSource, title: String, options: SignOptions) -> AsyncStream<InstallStage> {
        installCount += 1
        let failThisTime = title.lowercased().contains("fail")
        return AsyncStream { continuation in
            let task = Task { @MainActor in
                let started = Date()
                func step(_ s: InstallStage, _ ms: Int) async -> Bool {
                    continuation.yield(s)
                    try? await Task.sleep(for: .milliseconds(ms))
                    return !Task.isCancelled
                }
                continuation.yield(.queued)
                if case .remote = source {
                    let total: Int64 = 146_182_910
                    for i in stride(from: 0, through: 20, by: 1) {
                        guard await step(.downloading(received: total * Int64(i) / 20, total: total), 90) else { break }
                    }
                }
                guard await step(.preparing, 600) else { continuation.finish(); return }
                for f in stride(from: 0.0, through: 1.0, by: 0.1) {
                    guard await step(.signing(fraction: f), 280) else { continuation.finish(); return }
                }
                guard await step(.verifying, 400) else { continuation.finish(); return }
                if failThisTime {
                    continuation.yield(.failed(InstallFailure(
                        title: "Install didn't start", reason: "iOS didn't ask for the app within 20 seconds.",
                        action: "Try Again", log: "watchdog: no manifest request in 20 s\nendpoint https://fastsign.dev/local/manifest.plist")))
                    continuation.finish(); return
                }
                guard await step(.openingPrompt, 300) else { continuation.finish(); return }
                guard await step(.waitingForApproval, 2600) else { continuation.finish(); return }
                for f in stride(from: 0.0, through: 1.0, by: 0.05) {
                    guard await step(.installing(fraction: f), 160) else { continuation.finish(); return }
                }
                continuation.yield(.done(seconds: Date().timeIntervalSince(started)))
                continuation.finish()
            }
            self.current = task
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func cancel() { current?.cancel() }

    /// The contract's install() doesn't carry the bundle ID, so the preview trusts the UI's own records.
    func isInstalled(bundleID: String) -> Bool {
        let records = Disk.load([InstalledApp].self, "library.json") ?? []
        return records.contains { $0.installedBundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func open(bundleID: String) -> Bool { isInstalled(bundleID: bundleID) }
}
