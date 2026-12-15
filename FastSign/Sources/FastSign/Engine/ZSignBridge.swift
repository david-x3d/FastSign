// Swift wrappers over FastSign's zsign C API (Sources/ZSign/include/zsign_api.h).
// All calls are synchronous and potentially slow: call them off the main actor.

import Foundation
import ZSign

struct ZSignFailure: Error, Sendable, CustomStringConvertible {
    var code: Int32
    var reason: String
    var file: String
    var description: String { file.isEmpty ? reason : "\(reason) (\(file))" }
    /// B22: the disk filled up while unzipping, signing or zipping.
    var noSpace: Bool { code == Int32(ZS_ERR_NOSPACE) }
}

struct P12Identity: Sendable {
    var commonName: String
    var serialHex: String
    var ocspURL: String
    var sha256: String
    var notBefore: Date
    var notAfter: Date
    var leafDER: Data
    var issuerDER: Data?
}

struct MachOFacts: Sendable {
    var isMachO = false
    var slices = 0
    var fileType = 0
    var encrypted = false
    var signed = false
    var hasArm64 = false
    var hasArm64e = false
    var minimumOS = ""
    var entitlements: String?
    var dylibs: [String] = []
}

enum ZS {
    static let ok: Int32 = 0
    static let needsPassword: Int32 = 5
    static let wrongPassword: Int32 = 6

    private static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            guard let base = bytes.baseAddress else { return "" }
            let len = strnlen(base, bytes.count)
            return String(decoding: UnsafeRawBufferPointer(start: base, count: len), as: UTF8.self)
        }
    }

    private static func failure(_ code: Int32, _ e: zs_error) -> ZSignFailure {
        ZSignFailure(code: code, reason: string(e.reason), file: string(e.file))
    }

    // MARK: Signing

    struct SignRequest: Sendable {
        var appFolder: URL           // folder that holds Payload/
        var p12: URL
        var password: String
        var profile: URL
        // No bundle ID or display name here: Info.plist edits go through InfoPlistEditor before signing.
        var defaultEntitlements: URL?
        var entitlements: [String: URL] = [:]   // bundle path relative to the app ("/" = app) -> plist
        var removeBundles: [String] = []
        var removeWatch = true
        var strict = true
    }

    final class LogBox {
        let handler: @Sendable (Int, String) -> Void
        init(_ h: @escaping @Sendable (Int, String) -> Void) { handler = h }
    }

    static func sign(_ r: SignRequest, log: @escaping @Sendable (Int, String) -> Void) throws {
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }
        func c(_ s: String?) -> UnsafePointer<CChar>? {
            guard let s else { return nil }
            let p = strdup(s)!
            cStrings.append(p)
            return UnsafePointer(p)
        }
        let keys = r.entitlements.keys.sorted()
        var entKeys: [UnsafePointer<CChar>?] = keys.map { c($0) }
        var entPaths: [UnsafePointer<CChar>?] = keys.map { c(r.entitlements[$0]!.path) }
        var removes: [UnsafePointer<CChar>?] = r.removeBundles.map { c($0) }

        let box = LogBox(log)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<LogBox>.fromOpaque(ctx).release() }

        var req = zs_sign_request()
        req.app_path = c(r.appFolder.path)
        req.p12_path = c(r.p12.path)
        req.password = c(r.password)
        req.profile_path = c(r.profile.path)
        req.default_entitlements_path = c(r.defaultEntitlements?.path)
        req.entitlement_count = Int32(keys.count)
        req.remove_count = Int32(removes.count)
        req.remove_watch = r.removeWatch ? 1 : 0
        req.strict = r.strict ? 1 : 0
        req.log_ctx = ctx
        req.log = { level, msg, ctx in
            guard let ctx, let msg else { return }
            Unmanaged<LogBox>.fromOpaque(ctx).takeUnretainedValue().handler(Int(level), String(cString: msg))
        }
        var e = zs_error()
        let rc: Int32 = entKeys.withUnsafeMutableBufferPointer { kb in
            entPaths.withUnsafeMutableBufferPointer { pb in
                removes.withUnsafeMutableBufferPointer { rb in
                    req.entitlement_bundles = UnsafePointer(kb.baseAddress)
                    req.entitlement_paths = UnsafePointer(pb.baseAddress)
                    req.remove_bundles = UnsafePointer(rb.baseAddress)
                    return zs_sign(&req, &e)
                }
            }
        }
        // Best effort: wipe the password copy.
        if let p = req.password { memset(UnsafeMutableRawPointer(mutating: p), 0, strlen(p)) }
        if rc != ok { throw failure(rc, e) }
    }

    // MARK: Zip

    /// ipa: only Payload/ is extracted and symlinks are created (refused if they point outside the app, B27, B35).
    /// Without it (certificate zips) symlink entries are left out.
    static func unzip(_ zip: URL, to dest: URL, strict: Bool = true, ipa: Bool = false) throws {
        var e = zs_error()
        let flags = (strict ? Int32(ZS_UNZIP_STRICT) : 0) | (ipa ? Int32(ZS_UNZIP_IPA) : 0)
        let rc = zs_unzip(zip.path, dest.path, flags, &e)
        if rc != ok { throw failure(rc, e) }
    }

    static func zip(folder: URL, to out: URL, level: Int32 = 0) throws {
        var e = zs_error()
        let rc = zs_zip(folder.path, out.path, level, &e)
        if rc != ok { throw failure(rc, e) }
    }

    // MARK: Certificates

    static func cmsContent(_ data: Data) -> Data? {
        var out: UnsafeMutableRawPointer?
        var len = 0
        let rc = data.withUnsafeBytes { zs_cms_content($0.baseAddress, $0.count, &out, &len) }
        guard rc == ok, let out else { return nil }
        defer { zs_free(out) }
        return Data(bytes: out, count: len)
    }

    private static func identity(_ id: zs_identity) -> P12Identity {
        P12Identity(
            commonName: string(id.common_name),
            serialHex: string(id.serial_hex),
            ocspURL: string(id.ocsp_url),
            sha256: string(id.sha256_hex),
            notBefore: Date(timeIntervalSince1970: TimeInterval(id.not_before)),
            notAfter: Date(timeIntervalSince1970: TimeInterval(id.not_after)),
            leafDER: id.leaf_der.map { Data(bytes: $0, count: id.leaf_der_len) } ?? Data(),
            issuerDER: id.issuer_der.map { Data(bytes: $0, count: id.issuer_der_len) }
        )
    }

    /// Throws ZSignFailure with code needsPassword / wrongPassword when relevant.
    static func openP12(_ url: URL, password: String?) throws -> P12Identity {
        var id = zs_identity()
        var e = zs_error()
        let rc: Int32
        if let password {
            rc = zs_p12_open(url.path, password, &id, &e)
        } else {
            rc = zs_p12_open(url.path, nil, &id, &e)
        }
        defer { zs_identity_free(&id) }
        if rc != ok { throw failure(rc, e) }
        return identity(id)
    }

    static func certInfo(_ der: Data) -> P12Identity? {
        var id = zs_identity()
        let rc = der.withUnsafeBytes { zs_cert_info($0.baseAddress, $0.count, &id) }
        defer { zs_identity_free(&id) }
        return rc == ok ? identity(id) : nil
    }

    static func ocspRequest(leaf: Data, issuer: Data) -> Data? {
        var out: UnsafeMutableRawPointer?
        var len = 0
        let rc = leaf.withUnsafeBytes { l in
            issuer.withUnsafeBytes { i in zs_ocsp_request(l.baseAddress, l.count, i.baseAddress, i.count, &out, &len) }
        }
        guard rc == ok, let out else { return nil }
        defer { zs_free(out) }
        return Data(bytes: out, count: len)
    }

    /// 0 good, 1 revoked, 2 unknown; nil if the response can't be read.
    static func ocspParse(_ resp: Data, leaf: Data, issuer: Data) -> (status: Int, revokedAt: Date?)? {
        var status: Int32 = 2
        var revoked: Int64 = 0
        let rc = resp.withUnsafeBytes { r in
            leaf.withUnsafeBytes { l in
                issuer.withUnsafeBytes { i in
                    zs_ocsp_parse(r.baseAddress, r.count, l.baseAddress, l.count, i.baseAddress, i.count, &status, &revoked)
                }
            }
        }
        guard rc == ok else { return nil }
        return (Int(status), revoked > 0 ? Date(timeIntervalSince1970: TimeInterval(revoked)) : nil)
    }

    // MARK: Mach-O

    static func inspectMachO(_ url: URL) -> MachOFacts {
        var info = zs_macho_info()
        guard zs_macho_inspect(url.path, &info) == ok else { return MachOFacts() }
        defer { zs_macho_info_free(&info) }
        var f = MachOFacts()
        f.isMachO = info.is_macho != 0
        f.slices = Int(info.slices)
        f.fileType = Int(info.file_type)
        f.encrypted = info.encrypted != 0
        f.signed = info.signed_ != 0
        f.hasArm64 = info.has_arm64 != 0
        f.hasArm64e = info.has_arm64e != 0
        f.minimumOS = string(info.min_os)
        f.entitlements = info.entitlements.map { String(cString: $0) }
        f.dylibs = info.dylibs.map { String(cString: $0).split(separator: "\n").map(String.init) } ?? []
        return f
    }

    /// Returns the signed entitlements XML (may be nil for libraries).
    static func verifyMachO(_ url: URL, bundleDir: URL?) throws -> String? {
        var e = zs_error()
        var ent: UnsafeMutablePointer<CChar>?
        let rc = zs_verify_macho(url.path, bundleDir?.path, &ent, &e)
        defer { if let ent { free(ent) } }
        if rc != ok { throw failure(rc, e) }
        return ent.map { String(cString: $0) }
    }

    /// Whether the signer treats this file as code: the same bounds-checked probe zs_sign uses, so a Java class
    /// or a broken fat header (CA FE BA BE) is a resource here too. FAT_MAGIC_64 counts as code: the
    /// signer refuses it by name.
    /// SHA-256 of a whole file, or nil when it can't be read (B34 seal check).
    static func sha256(_ url: URL) -> Data? {
        var out = [UInt8](repeating: 0, count: 32)
        return zs_sha256_file(url.path, &out) == ok ? Data(out) : nil
    }

    static func isMachO(_ url: URL) -> Bool {
        zs_macho_kind(url.path) != 0
    }
}
