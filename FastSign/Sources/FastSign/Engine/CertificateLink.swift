import Foundation

/// A link that carries a certificate.
enum CertificateLink: Sendable, Equatable {
    /// fastsign://import-certificate or feather://import-certificate, ?p12=<b64>&mobileprovision=<b64>&password=<b64>
    /// (Feather's parameters). Everything is in the link itself: nothing is fetched.
    case inline(p12: Data, profile: Data, password: String)

    /// The schemes whose import-certificate links are read. Only fastsign is claimed in Info.plist; feather links
    /// arrive by paste.
    static let schemes: Set<String> = ["fastsign", "feather"]

    /// Longest link read: the largest .p12 and profile the intake accepts, in base64, plus room for the rest.
    static let maxLinkBytes = (CertificateIntake.maxIdentityBytes + CertificateIntake.maxProfileBytes) / 3 * 4 + 8_192

    static func parse(_ url: URL) -> CertificateLink? {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme), url.host?.lowercased() == "import-certificate",
              url.absoluteString.utf8.count <= maxLinkBytes,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> Data? {
            guard let raw = items.first(where: { $0.name == name })?.value else { return nil }
            return base64(raw.removingPercentEncoding ?? raw)
        }
        guard let p12 = value("p12"), let profile = value("mobileprovision") else { return nil }
        let password = value("password").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return .inline(p12: p12, profile: profile, password: password)
    }

    private static func base64(_ string: String) -> Data? {
        var padded = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: " ", with: "+")
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded)
    }
}
