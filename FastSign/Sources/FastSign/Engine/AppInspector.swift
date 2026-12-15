import Foundation

/// Inspects an IPA (without unpacking) or an unpacked .app folder.
enum AppInspector {
    enum InspectError: Error, LocalizedError {
        case notAnApp(String)
        var errorDescription: String? {
            switch self { case .notAnApp(let s): return s }
        }
    }

    /// Paths are relative to the .app root.
    private protocol Source {
        var files: [(path: String, size: UInt64)] { get }
        func read(_ path: String, limit: Int) throws -> Data
        /// A local file for Mach-O parsing (may be a truncated temporary copy).
        func machOFile(_ path: String) throws -> (url: URL, temporary: Bool)
    }

    private struct IPASource: Source {
        let zip: ZipReader
        let prefix: String         // "Payload/X.app/"
        let files: [(path: String, size: UInt64)]
        let scratch: URL

        init(url: URL, scratch: URL) throws {
            let z: ZipReader
            do { z = try ZipReader(url: url) } catch {
                throw InspectError.notAnApp("This file isn't a valid IPA. Download it again.")
            }
            zip = z
            guard let app = z.entries.lazy.map(\.name).first(where: { n in
                n.hasPrefix("Payload/") && n.split(separator: "/").count >= 2 && n.split(separator: "/")[1].hasSuffix(".app")
            }) else { throw InspectError.notAnApp("This IPA has no app inside (no Payload folder).") }
            let comps = app.split(separator: "/")
            prefix = "Payload/\(comps[1])/"
            let pre = prefix
            files = z.entries.filter { !$0.isDirectory && $0.name.hasPrefix(pre) }.map { (String($0.name.dropFirst(pre.count)), $0.size) }
            self.scratch = scratch
        }

        func read(_ path: String, limit: Int) throws -> Data {
            guard let e = zip.entry(prefix + path) else { throw InspectError.notAnApp("Missing \(path).") }
            return try zip.read(e, limit: limit)
        }

        func machOFile(_ path: String) throws -> (url: URL, temporary: Bool) {
            guard let e = zip.entry(prefix + path) else { throw InspectError.notAnApp("Missing \(path).") }
            // Thin binaries keep their load commands at the start; fat ones need the whole file.
            let head = try zip.read(e, limit: 4)
            let fat = head == Data([0xca, 0xfe, 0xba, 0xbe]) || head == Data([0xca, 0xfe, 0xba, 0xbf])
            let data = try zip.read(e, limit: fat ? Int.max : 4 << 20)
            let out = scratch.appendingPathComponent(UUID().uuidString)
            try data.write(to: out)
            return (out, true)
        }
    }

    private struct FolderSource: Source {
        let root: URL
        let files: [(path: String, size: UInt64)]

        init(app: URL) {
            root = app
            var list: [(String, UInt64)] = []
            let base = app.standardizedFileURL.path + "/"
            if let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
                for case let u as URL in e {
                    let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard v?.isRegularFile == true else { continue }
                    let p = u.standardizedFileURL.path
                    list.append((p.hasPrefix(base) ? String(p.dropFirst(base.count)) : u.lastPathComponent, UInt64(v?.fileSize ?? 0)))
                }
            }
            files = list
        }

        func read(_ path: String, limit: Int) throws -> Data {
            let fh = try FileHandle(forReadingFrom: root.appendingPathComponent(path))
            defer { try? fh.close() }
            return try fh.read(upToCount: limit) ?? Data()
        }

        func machOFile(_ path: String) throws -> (url: URL, temporary: Bool) { (root.appendingPathComponent(path), false) }
    }

    static func inspect(ipa: URL) throws -> AppInspection {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("inspect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try inspect(source: IPASource(url: ipa, scratch: scratch))
    }

    static func inspect(app: URL) throws -> AppInspection {
        try inspect(source: FolderSource(app: app))
    }

    /// Payload/<X>.app inside an unpacked folder.
    static func findApp(in folder: URL) -> URL? {
        let payload = folder.appendingPathComponent("Payload")
        let dir = FileManager.default.fileExists(atPath: payload.path) ? payload : folder
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "app" }
    }

    private static func plist(_ data: Data) -> [String: Any] {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    private static func inspect(source: Source) throws -> AppInspection {
        guard let infoData = try? source.read("Info.plist", limit: 4 << 20) else {
            throw InspectError.notAnApp("The app's Info.plist is missing.")
        }
        let info = plist(infoData)
        guard let bundleID = info["CFBundleIdentifier"] as? String, let exe = info["CFBundleExecutable"] as? String else {
            throw InspectError.notAnApp("The app's Info.plist has no bundle ID or executable.")
        }
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? exe
        let total = source.files.reduce(UInt64(0)) { $0 + $1.size }

        // Executables to check: the app's, each nested bundle's, and every loose dylib.
        var bundles: [String] = []   // relative bundle dirs ("" = app)
        var dylibFiles: [String] = []
        var extensions: [String] = []
        for (path, _) in source.files {
            if path.hasSuffix("/Info.plist") {
                let dir = String(path.dropLast("/Info.plist".count))
                let last = dir.split(separator: "/").last.map(String.init) ?? ""
                if [".appex", ".framework", ".app"].contains(where: { last.hasSuffix($0) }) { bundles.append(dir) }
                if last.hasSuffix(".appex"), dir.split(separator: "/").count == 2 { extensions.append(last) }
            }
            if path.hasSuffix(".dylib") { dylibFiles.append(path) }
        }
        var encryptedParts: [String] = []
        var minOS = info["MinimumOSVersion"] as? String ?? ""
        var injected: [String] = []
        var arm64: Bool?

        func checkMachO(_ rel: String, main: Bool) {
            guard let (url, temp) = try? source.machOFile(rel) else { return }
            defer { if temp { try? FileManager.default.removeItem(at: url) } }
            let f = ZS.inspectMachO(url)
            guard f.isMachO else { return }
            if f.encrypted { encryptedParts.append(rel) }
            if main {
                arm64 = f.hasArm64 || f.hasArm64e
                if !f.minimumOS.isEmpty, compareVersions(f.minimumOS, minOS) > 0 { minOS = f.minimumOS }
                for d in f.dylibs where isTweakLoad(d) { injected.append((d as NSString).lastPathComponent) }
            }
        }
        checkMachO(exe, main: true)
        for b in bundles {
            guard let d = try? source.read(b + "/Info.plist", limit: 1 << 20),
                  let e = plist(d)["CFBundleExecutable"] as? String else { continue }
            checkMachO(b + "/" + e, main: false)
        }
        for d in dylibFiles {
            checkMachO(d, main: false)
            let n = (d as NSString).lastPathComponent
            if !n.hasPrefix("libswift") { injected.append(n) }
        }

        return AppInspection(
            name: name,
            bundleID: bundleID,
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            minimumOS: minOS,
            sizeBytes: Int64(total),
            encrypted: !encryptedParts.isEmpty,
            injectedLibraries: Array(Set(injected)).sorted(),
            extensions: extensions.sorted(),
            iconPNG: icon(info: info, source: source),
            encryptedParts: Array(Set(encryptedParts)).sorted(),
            deviceFamily: deviceFamily(info),
            requiredCapabilities: requiredCapabilities(info),
            arm64: arm64
        )
    }

    // MARK: C5: will it install on this kind of device

    /// UIDeviceFamily as numbers (a single number or strings are accepted too). nil when absent.
    static func deviceFamily(_ info: [String: Any]) -> [Int]? {
        let raw = info["UIDeviceFamily"]
        let list: [Any] = (raw as? [Any]) ?? (raw.map { [$0] } ?? [])
        let out = list.compactMap { v -> Int? in (v as? Int) ?? (v as? String).flatMap { Int($0) } }
        return out.isEmpty ? nil : out
    }

    /// UIRequiredDeviceCapabilities: an array of names, or a dictionary where true means required.
    static func requiredCapabilities(_ info: [String: Any]) -> [String]? {
        if let a = info["UIRequiredDeviceCapabilities"] as? [String] { return a.sorted() }
        if let d = info["UIRequiredDeviceCapabilities"] as? [String: Any] {
            return d.compactMap { k, v in (v as? Bool) == true ? k : nil }.sorted()
        }
        return nil
    }

    struct DeviceFit: Equatable, Sendable {
        var blocker: Bool
        var value: String
        var detail: String
    }

    /// Capabilities an iPad never has, so iOS can refuse the app there. (armv7 is not one: 64-bit apps listed it for
    /// years and every arm64 device satisfies it.)
    static let missingOnPad = ["telephony": "a phone line", "sms": "text messaging", "gps": "GPS", "nfc": "an NFC reader"]

    /// What stops the app installing on this kind of device; nil when nothing known does. arm64e is no longer a
    /// question: every device iOS 17 supports runs arm64 and arm64e code.
    static func deviceFit(family: [Int]?, capabilities: [String]?, arm64: Bool? = nil, isPad: Bool) -> DeviceFit? {
        let device = isPad ? "iPad" : "iPhone"
        if arm64 == false {
            return DeviceFit(blocker: true, value: "32-bit only",
                             detail: "This app is 32-bit only. iOS stopped running 32-bit apps with iOS 11, so it can't open on this \(device).")
        }
        if let family, !family.isEmpty {
            if !family.contains(1) && !family.contains(2) {
                return DeviceFit(blocker: true, value: "Not for iOS", detail: "This app isn't made for iPhone or iPad, so iOS won't install it.")
            }
            if !isPad && !family.contains(1) {
                return DeviceFit(blocker: true, value: "iPad only", detail: "This app is made for iPad only, so iOS won't install it on an iPhone.")
            }
        }
        if isPad, let missing = capabilities?.compactMap({ missingOnPad[$0] }), !missing.isEmpty {
            let list = missing.count == 1 ? missing[0] : missing.dropLast().joined(separator: ", ") + " and " + missing.last!
            return DeviceFit(blocker: false, value: "Needs \(missing.count == 1 ? missing[0] : "more")",
                             detail: "This app says it needs \(list), which this \(device) doesn't have, so iOS may refuse it.")
        }
        return nil
    }

    /// Tweak frameworks and substrate shims (CydiaSubstrate, ElleKit, Orion, Cephei, ...).
    static func isTweakLoad(_ path: String) -> Bool {
        let p = path.lowercased()
        if p.hasPrefix("/system/") || p.hasPrefix("/usr/lib/") { return p.contains("substrate") || p.contains("ellekit") }
        let known = ["cydiasubstrate", "substrate", "ellekit", "orion", "cephei", "libhooker", "substitute"]
        return known.contains { p.contains($0) } || (p.hasSuffix(".dylib") && !p.contains("libswift"))
    }

    private static func icon(info: [String: Any], source: Source) -> Data? {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                names += primary["CFBundleIconFiles"] as? [String] ?? []
                if let n = primary["CFBundleIconName"] as? String { names.append(n) }
            }
        }
        names += info["CFBundleIconFiles"] as? [String] ?? []
        if let n = info["CFBundleIconFile"] as? String { names.append(n) }
        if names.isEmpty { names = ["AppIcon", "Icon"] }
        // Largest top-level PNG whose name starts with a declared icon name.
        let pngs = source.files.filter { f in
            !f.path.contains("/") && f.path.lowercased().hasSuffix(".png") && names.contains { f.path.hasPrefix($0) }
        }
        guard let best = pngs.max(by: { $0.size < $1.size }), best.size < 4 << 20 else { return nil }
        return try? source.read(best.path, limit: Int(best.size))
    }

    /// -1, 0, 1 like strcmp for dotted versions.
    static func compareVersions(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }
}
