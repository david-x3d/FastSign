import Foundation

/// OCSP straight to Apple. Best effort and never throws: any failure is "unknown" (revoked nil), which
/// never blocks an import. The response signature isn't verified yet, so a forged "good" is possible on a
/// hostile network; a forged "revoked" only stops an import.
enum RevocationCheck {
    static let fallbackResponder = URL(string: "http://ocsp.apple.com/ocsp03-wwdrg3")!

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
            for l in leaves.prefix(8) {
                group.addTask { (l.sha256, await check(leaf: l.leaf, issuer: l.issuer)) }
            }
            var out: [String: CertificateIntake.Revocation] = [:]
            for await (k, v) in group { out[k] = v }
            return out
        }
    }
}
