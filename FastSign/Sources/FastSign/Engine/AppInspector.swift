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

        func checkMachO(_ rel: String, main: Bool) {
            guard let (url, temp) = try? source.machOFile(rel) else { return }
            defer { if temp { try? FileManager.default.removeItem(at: url) } }
            let f = ZS.inspectMachO(url)
            guard f.isMachO else { return }
            if f.encrypted { encryptedParts.append(rel) }
            if main {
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
            encryptedParts: Array(Set(encryptedParts)).sorted()
        )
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
