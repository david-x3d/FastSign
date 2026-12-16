// Swift wrappers over Sources/ZSign/include/fs_cert.h (certificate intake). Thread-safe, no zsign state.

import Foundation
import ZSign

enum CertCrypto {
    enum OpenResult: Sendable {
        case opened(Opened)
        case needsPassword, wrongPassword, notIdentity, noKey, keyMismatch, unsupported, failed
    }

    struct Opened: Sendable {
        var leafDER: Data
        var issuerDER: Data?
        var p12: Data             // re-exported under the export password
        var spkiSHA256: String
    }

    /// Opens a DER .p12, a PEM bundle or a base64 .p12, and re-exports it under `exportPassword`.
    static func open(_ data: Data, password: String, exportPassword: String) -> OpenResult {
        var id = fs_identity()
        var reason = [CChar](repeating: 0, count: 256)
        let rc = data.withUnsafeBytes { raw in
            fs_identity_open(raw.baseAddress, raw.count, password, exportPassword, &id, &reason, reason.count)
        }
        defer { fs_identity_free(&id) }
        switch Int(rc) {
        case Int(FS_OK):
            let spki = withUnsafeBytes(of: id.spki_sha256) { String(decoding: $0.prefix(64), as: UTF8.self) }
            return .opened(Opened(
                leafDER: Data(bytes: id.leaf.data, count: id.leaf.len),
                issuerDER: id.issuer.len > 0 ? Data(bytes: id.issuer.data, count: id.issuer.len) : nil,
                p12: Data(bytes: id.p12.data, count: id.p12.len),
                spkiSHA256: spki))
        case Int(FS_NEEDS_PASSWORD): return .needsPassword
        case Int(FS_WRONG_PASSWORD): return .wrongPassword
        case Int(FS_NOT_IDENTITY): return .notIdentity
        case Int(FS_NO_KEY): return .noKey
        case Int(FS_KEY_MISMATCH): return .keyMismatch
        case Int(FS_UNSUPPORTED): return .unsupported
        default: return .failed
        }
    }

    static func isPKCS12(_ data: Data) -> Bool { data.withUnsafeBytes { fs_is_pkcs12($0.baseAddress, $0.count) == 1 } }
    static func isX509(_ data: Data) -> Bool { data.withUnsafeBytes { fs_is_x509($0.baseAddress, $0.count) == 1 } }

    static func spkiSHA256(_ der: Data) -> String? {
        var out = [CChar](repeating: 0, count: 65)
        let rc = der.withUnsafeBytes { fs_cert_spki_sha256($0.baseAddress, $0.count, &out) }
        return rc == FS_OK ? String(decoding: out.prefix(64).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// Is this .mobileprovision signed by Apple (or by `extraRootPEM`, tests only)?
    static func appleSigned(_ profile: Data, extraRootPEM: String? = nil) -> Bool {
        profile.withUnsafeBytes { fs_cms_verify($0.baseAddress, $0.count, extraRootPEM) == 1 }
    }

    static func inflate(_ data: Data, size: Int) -> Data? {
        guard size >= 0 else { return nil }
        if size == 0 { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in fs_inflate_raw(input.baseAddress, input.count, output.baseAddress, size) }
        }
        return written == size ? out : nil
    }

    static func crc32(_ data: Data) -> UInt32 { data.withUnsafeBytes { fs_crc32($0.baseAddress, $0.count) } }
}
