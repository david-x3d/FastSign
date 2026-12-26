import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Asks Apple if a certificate is revoked. If we can't find out it's "unknown", and that never stops you. We only
/// believe an answer that Apple signed and that isn't old, so nobody on your Wi-Fi can make one up.
enum RevocationCheck {
    static let fallbackResponder = URL(string: "http://ocsp.apple.com/ocsp03-wwdrg3")!
    static let interval: TimeInterval = 3600

    /// Whether to ask again. Once an hour at most, even if the last try didn't work, so browsing offline doesn't pile
    /// up requests. You can always ask from Library.
    static func due(checkedAt: Date?, triedAt: Date?, now: Date = Date()) -> Bool {
        [checkedAt, triedAt].allSatisfy { date in date.map { now.timeIntervalSince($0) >= interval } ?? true }
    }

    static func check(leaf: Data, issuer: Data?, timeout: TimeInterval = 6) async -> CertificateIntake.Revocation {
        guard let info = ZS.certInfo(leaf), let issuer = issuer ?? info.issuerDER,
              let body = ZS.ocspRequest(leaf: leaf, issuer: issuer) else { return .init(revoked: nil) }
        let responder = URL(string: info.ocspURL).flatMap { $0.scheme == nil ? nil : $0 } ?? fallbackResponder
        var req = URLRequest(url: responder, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let parsed = ZS.ocspParse(data, leaf: leaf, issuer: issuer) else { return .init(revoked: nil) }
        switch parsed.status {
        case 0: return .init(revoked: false)
        case 1: return .init(revoked: true, revokedAt: parsed.revokedAt)
        default: return .init(revoked: nil)
        }
    }

    /// Checks several leaves at once (the candidates in a ZIP), keyed by leaf SHA-256.
    static func check(_ leaves: [(sha256: String, leaf: Data, issuer: Data?)]) async -> [String: CertificateIntake.Revocation] {
        await withTaskGroup(of: (String, CertificateIntake.Revocation).self) { group in
            for entry in leaves.prefix(8) {
                group.addTask { (entry.sha256, await check(leaf: entry.leaf, issuer: entry.issuer)) }
            }
            var results: [String: CertificateIntake.Revocation] = [:]
            for await (sha256, revocation) in group { results[sha256] = revocation }
            return results
        }
    }
}
