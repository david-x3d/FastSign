// Swift wrappers over FastSign's zsign C API (Sources/ZSign/include/zsign_api.h).
// All calls are synchronous and potentially slow: call them off the main actor.

import Foundation
import ZSign

struct ZSignFailure: Error, Sendable, CustomStringConvertible {
    var code: Int32
    var reason: String
    var file: String
    var description: String { file.isEmpty ? reason : "\(reason) (\(file))" }
    /// The disk filled up while unzipping, signing or zipping.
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

    private static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            guard let base = bytes.baseAddress else { return "" }
            let length = strnlen(base, bytes.count)
            return String(decoding: UnsafeRawBufferPointer(start: base, count: length), as: UTF8.self)
        }
    }

    private static func failure(_ code: Int32, _ error: zs_error) -> ZSignFailure {
        ZSignFailure(code: code, reason: string(error.reason), file: string(error.file))
    }

    // MARK: - Signing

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

    private final class LogBox {
        let handler: @Sendable (Int, String) -> Void
        init(_ handler: @escaping @Sendable (Int, String) -> Void) { self.handler = handler }
    }

    static func sign(_ request: SignRequest, log: @escaping @Sendable (Int, String) -> Void) throws {
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }
        func cString(_ string: String?) -> UnsafePointer<CChar>? {
            guard let string else { return nil }
            let copy = strdup(string)!
            cStrings.append(copy)
            return UnsafePointer(copy)
        }
        let keys = request.entitlements.keys.sorted()
        var entitlementBundles: [UnsafePointer<CChar>?] = keys.map { cString($0) }
        var entitlementPaths: [UnsafePointer<CChar>?] = keys.map { cString(request.entitlements[$0]!.path) }
        var removes: [UnsafePointer<CChar>?] = request.removeBundles.map { cString($0) }

        let context = Unmanaged.passRetained(LogBox(log)).toOpaque()
        defer { Unmanaged<LogBox>.fromOpaque(context).release() }

        var req = zs_sign_request()
        req.app_path = cString(request.appFolder.path)
        req.p12_path = cString(request.p12.path)
        req.password = cString(request.password)
        req.profile_path = cString(request.profile.path)
        req.default_entitlements_path = cString(request.defaultEntitlements?.path)
        req.entitlement_count = Int32(keys.count)
        req.remove_count = Int32(removes.count)
        req.remove_watch = request.removeWatch ? 1 : 0
        req.strict = request.strict ? 1 : 0
        req.log_ctx = context
        req.log = { level, message, context in
            guard let context, let message else { return }
            Unmanaged<LogBox>.fromOpaque(context).takeUnretainedValue().handler(Int(level), String(cString: message))
        }
        var error = zs_error()
        let rc: Int32 = entitlementBundles.withUnsafeMutableBufferPointer { bundles in
            entitlementPaths.withUnsafeMutableBufferPointer { paths in
                removes.withUnsafeMutableBufferPointer { removeBundles in
                    req.entitlement_bundles = UnsafePointer(bundles.baseAddress)
                    req.entitlement_paths = UnsafePointer(paths.baseAddress)
                    req.remove_bundles = UnsafePointer(removeBundles.baseAddress)
                    return zs_sign(&req, &error)
                }
            }
        }
        // Best effort: wipe the password copy.
        if let password = req.password { memset(UnsafeMutableRawPointer(mutating: password), 0, strlen(password)) }
        if rc != ok { throw failure(rc, error) }
    }

    // MARK: - Zip

    /// ipa: only Payload/ is extracted and symlinks are created (refused if they point outside the app).
    /// Without it (certificate zips) symlink entries are left out.
    static func unzip(_ zip: URL, to dest: URL, strict: Bool = true, ipa: Bool = false) throws {
        var error = zs_error()
        let flags = (strict ? Int32(ZS_UNZIP_STRICT) : 0) | (ipa ? Int32(ZS_UNZIP_IPA) : 0)
        let rc = zs_unzip(zip.path, dest.path, flags, &error)
        if rc != ok { throw failure(rc, error) }
    }

    static func zip(folder: URL, to out: URL, level: Int32 = 0) throws {
        var error = zs_error()
        let rc = zs_zip(folder.path, out.path, level, &error)
        if rc != ok { throw failure(rc, error) }
    }

    // MARK: - Certificates

    static func cmsContent(_ data: Data) -> Data? {
        var out: UnsafeMutableRawPointer?
        var length = 0
        let rc = data.withUnsafeBytes { zs_cms_content($0.baseAddress, $0.count, &out, &length) }
        guard rc == ok, let out else { return nil }
        defer { zs_free(out) }
        return Data(bytes: out, count: length)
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

    /// Throws ZSignFailure, with zsign's own code when the password is missing or wrong.
    static func openP12(_ url: URL, password: String?) throws -> P12Identity {
        var id = zs_identity()
        var error = zs_error()
        let rc: Int32
        if let password {
            rc = zs_p12_open(url.path, password, &id, &error)
        } else {
            rc = zs_p12_open(url.path, nil, &id, &error)
        }
        defer { zs_identity_free(&id) }
        if rc != ok { throw failure(rc, error) }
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
        var length = 0
        let rc = leaf.withUnsafeBytes { leafBytes in
            issuer.withUnsafeBytes { issuerBytes in
                zs_ocsp_request(leafBytes.baseAddress, leafBytes.count, issuerBytes.baseAddress, issuerBytes.count, &out, &length)
            }
        }
        guard rc == ok, let out else { return nil }
        defer { zs_free(out) }
        return Data(bytes: out, count: length)
    }

    /// 0 good, 1 revoked, 2 unknown; nil if the response can't be read.
    static func ocspParse(_ response: Data, leaf: Data, issuer: Data) -> (status: Int, revokedAt: Date?)? {
        var status: Int32 = 2
        var revoked: Int64 = 0
        let rc = response.withUnsafeBytes { responseBytes in
            leaf.withUnsafeBytes { leafBytes in
                issuer.withUnsafeBytes { issuerBytes in
                    zs_ocsp_parse(responseBytes.baseAddress, responseBytes.count, leafBytes.baseAddress, leafBytes.count,
                                  issuerBytes.baseAddress, issuerBytes.count, &status, &revoked)
                }
            }
        }
        guard rc == ok else { return nil }
        return (Int(status), revoked > 0 ? Date(timeIntervalSince1970: TimeInterval(revoked)) : nil)
    }

    // MARK: - Mach-O

    static func inspectMachO(_ url: URL) -> MachOFacts {
        var info = zs_macho_info()
        guard zs_macho_inspect(url.path, &info) == ok else { return MachOFacts() }
        defer { zs_macho_info_free(&info) }
        var facts = MachOFacts()
        facts.isMachO = info.is_macho != 0
        facts.slices = Int(info.slices)
        facts.fileType = Int(info.file_type)
        facts.encrypted = info.encrypted != 0
        facts.signed = info.signed_ != 0
        facts.hasArm64 = info.has_arm64 != 0
        facts.hasArm64e = info.has_arm64e != 0
        facts.minimumOS = string(info.min_os)
        facts.entitlements = info.entitlements.map { String(cString: $0) }
        facts.dylibs = info.dylibs.map { String(cString: $0).split(separator: "\n").map(String.init) } ?? []
        return facts
    }

    /// Returns the signed entitlements XML (may be nil for libraries).
    static func verifyMachO(_ url: URL, bundleDir: URL?) throws -> String? {
        var error = zs_error()
        var entitlements: UnsafeMutablePointer<CChar>?
        let rc = zs_verify_macho(url.path, bundleDir?.path, &entitlements, &error)
        defer { if let entitlements { free(entitlements) } }
        if rc != ok { throw failure(rc, error) }
        return entitlements.map { String(cString: $0) }
    }

    /// SHA-256 of a whole file, or nil when it can't be read.
    static func sha256(_ url: URL) -> Data? {
        var out = [UInt8](repeating: 0, count: 32)
        return zs_sha256_file(url.path, &out) == ok ? Data(out) : nil
    }

    /// Whether the signer treats this file as code: the same bounds-checked probe zs_sign uses, so a Java class
    /// or a broken fat header (CA FE BA BE) is a resource here too. FAT_MAGIC_64 counts as code: the signer
    /// refuses it by name.
    static func isMachO(_ url: URL) -> Bool {
        zs_macho_kind(url.path) != 0
    }
}
