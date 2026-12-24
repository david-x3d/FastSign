import Foundation

/// Inspects an IPA (without unpacking) or an unpacked .app folder.
enum AppInspector {
    enum InspectError: Error, LocalizedError {
        case notAnApp(String)
        var errorDescription: String? {
            switch self { case .notAnApp(let message): return message }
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
            let zip: ZipReader
            do { zip = try ZipReader(url: url) } catch {
                throw InspectError.notAnApp("This file isn't a valid IPA. Download it again.")
            }
            guard let appFolder = zip.entries.lazy.filter({ $0.name.hasPrefix("Payload/") })
                .map({ $0.name.split(separator: "/") })
                .first(where: { $0.count >= 2 && $0[1].hasSuffix(".app") })?[1]
            else { throw InspectError.notAnApp("This IPA has no app inside (no Payload folder).") }
            let prefix = "Payload/\(appFolder)/"
            self.zip = zip
            self.prefix = prefix
            files = zip.entries.filter { !$0.isDirectory && $0.name.hasPrefix(prefix) }
                .map { (String($0.name.dropFirst(prefix.count)), $0.size) }
            self.scratch = scratch
        }

        func read(_ path: String, limit: Int) throws -> Data {
            guard let entry = zip.entry(prefix + path) else { throw InspectError.notAnApp("Missing \(path).") }
            return try zip.read(entry, limit: limit)
        }

        func machOFile(_ path: String) throws -> (url: URL, temporary: Bool) {
            guard let entry = zip.entry(prefix + path) else { throw InspectError.notAnApp("Missing \(path).") }
            // Thin binaries keep their load commands at the start; fat ones need the whole file.
            let head = try zip.read(entry, limit: 4)
            let fat = [Data([0xca, 0xfe, 0xba, 0xbe]), Data([0xca, 0xfe, 0xba, 0xbf]),
                       Data([0xbe, 0xba, 0xfe, 0xca]), Data([0xbf, 0xba, 0xfe, 0xca])].contains(head)
            let data = try zip.read(entry, limit: fat ? Int.max : 4 << 20)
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
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
            if let walk = FileManager.default.enumerator(at: app, includingPropertiesForKeys: Array(keys)) {
                for case let url as URL in walk {
                    let values = try? url.resourceValues(forKeys: keys)
                    guard values?.isRegularFile == true else { continue }
                    let path = url.standardizedFileURL.path
                    let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
                    list.append((relative, UInt64(values?.fileSize ?? 0)))
                }
            }
            files = list
        }

        func read(_ path: String, limit: Int) throws -> Data {
            let handle = try FileHandle(forReadingFrom: root.appendingPathComponent(path))
            defer { try? handle.close() }
            return try handle.read(upToCount: limit) ?? Data()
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

    /// What signing needs to know of an unpacked app: the same answers as `inspect(app:)`, without the icon, the size
    /// and the rest that is only for showing.
    struct SigningFacts {
        var bundleID: String, version: String, build: String, encryptedParts: [String]
        /// TweakLine.names, before FastSign changes anything.
        var inside: [String]
    }

    static func signingFacts(app: URL) throws -> SigningFacts {
        guard let infoData = try? Data(contentsOf: app.appendingPathComponent("Info.plist")) else {
            throw InspectError.notAnApp("The app's Info.plist is missing.")
        }
        let info = plist(infoData)
        guard let bundleID = info["CFBundleIdentifier"] as? String, let exe = info["CFBundleExecutable"] as? String else {
            throw InspectError.notAnApp("The app's Info.plist has no bundle ID or executable.")
        }
        var encrypted: Set<String> = []
        let files = FileTree.list(app.path).filter { $0.kind == .file }.map(\.rel)
        // The executable by its own name too, which may be a link.
        for path in [exe] + files
        where isMachOMagic(FileTree.head(app.path + "/" + path, 4)) {
            let macho = ZS.inspectMachO(app.appendingPathComponent(path))
            if macho.isMachO && macho.encrypted { encrypted.insert(path) }
        }
        return SigningFacts(bundleID: bundleID, version: info["CFBundleShortVersionString"] as? String ?? "",
                            build: info["CFBundleVersion"] as? String ?? "", encryptedParts: encrypted.sorted(),
                            inside: TweakLine.names(in: files))
    }

    /// Thin and fat Mach-O magics in either byte order; other files are skipped before anything else is read.
    private static func isMachOMagic(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1], b[2], b[3]) {
        case (0xce, 0xfa, 0xed, 0xfe), (0xfe, 0xed, 0xfa, 0xce),
             (0xcf, 0xfa, 0xed, 0xfe), (0xfe, 0xed, 0xfa, 0xcf),
             (0xca, 0xfe, 0xba, 0xbe), (0xbe, 0xba, 0xfe, 0xca),
             (0xca, 0xfe, 0xba, 0xbf), (0xbf, 0xba, 0xfe, 0xca):
            return true
        default:
            return false
        }
    }

    private static func inspect(source: Source) throws -> AppInspection {
        guard let infoData = try? source.read("Info.plist", limit: 4 << 20) else {
            throw InspectError.notAnApp("The app's Info.plist is missing.")
        }
        let info = plist(infoData)
        guard let bundleID = info["CFBundleIdentifier"] as? String, let exe = info["CFBundleExecutable"] as? String else {
            throw InspectError.notAnApp("The app's Info.plist has no bundle ID or executable.")
        }
        let name = InstallTitle.fromInfo(info)
        let total = source.files.reduce(UInt64(0)) { $0 + $1.size }

        // Every Mach-O the signer will touch is checked for App Store encryption, whatever bundle it sits in.
        var dylibFiles: [String] = []
        var extensions: [String] = []
        for (path, _) in source.files {
            if path.hasSuffix("/Info.plist") {
                let dir = String(path.dropLast("/Info.plist".count))
                let last = dir.split(separator: "/").last.map(String.init) ?? ""
                if last.hasSuffix(".appex"), dir.split(separator: "/").count == 2 { extensions.append(last) }
            }
            if path.hasSuffix(".dylib") { dylibFiles.append(path) }
        }
        var encryptedParts: [String] = []
        var minOS = info["MinimumOSVersion"] as? String ?? ""
        var injected: [String] = []
        var arm64: Bool?
        var builtForOS: String?

        func checkMachO(_ path: String, main: Bool) {
            guard let (url, temporary) = try? source.machOFile(path) else { return }
            defer { if temporary { try? FileManager.default.removeItem(at: url) } }
            let macho = ZS.inspectMachO(url)
            guard macho.isMachO else { return }
            if macho.encrypted { encryptedParts.append(path) }
            if main {
                arm64 = macho.hasArm64 || macho.hasArm64e
                if minOS.isEmpty { minOS = macho.minimumOS }
                else if compareVersions(macho.minimumOS, minOS) > 0 { builtForOS = macho.minimumOS }
                for dylib in macho.dylibs where isTweakLoad(dylib) { injected.append((dylib as NSString).lastPathComponent) }
            }
        }
        func looksLikeMachO(_ path: String) -> Bool {
            guard let head = try? source.read(path, limit: 4), head.count == 4 else { return false }
            return isMachOMagic([UInt8](head))
        }
        var checked = Set<String>()
        func checkFile(_ path: String, main: Bool) {
            guard checked.insert(path).inserted, looksLikeMachO(path) else { return }
            checkMachO(path, main: main)
        }
        checkFile(exe, main: true)
        for (path, _) in source.files { checkFile(path, main: false) }
        for dylib in dylibFiles {
            let fileName = (dylib as NSString).lastPathComponent
            if !fileName.hasPrefix("libswift") { injected.append(fileName) }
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
            arm64: arm64,
            builtForOS: builtForOS
        )
    }

    // MARK: - Will it install on this kind of device

    /// UIDeviceFamily as numbers (a single number or strings are accepted too). nil when absent.
    static func deviceFamily(_ info: [String: Any]) -> [Int]? {
        let raw = info["UIDeviceFamily"]
        let list: [Any] = (raw as? [Any]) ?? (raw.map { [$0] } ?? [])
        let families = list.compactMap { value -> Int? in (value as? Int) ?? (value as? String).flatMap { Int($0) } }
        return families.isEmpty ? nil : families
    }

    /// UIRequiredDeviceCapabilities: an array of names, or a dictionary where true means required.
    static func requiredCapabilities(_ info: [String: Any]) -> [String]? {
        let raw = info["UIRequiredDeviceCapabilities"]
        if let names = raw as? [String] { return names.sorted() }
        if let flags = raw as? [String: Any] {
            return flags.compactMap { name, value in (value as? Bool) == true ? name : nil }.sorted()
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
        let path = path.lowercased()
        if path.hasPrefix("/system/") || path.hasPrefix("/usr/lib/") {
            return path.contains("substrate") || path.contains("ellekit")
        }
        let known = ["cydiasubstrate", "substrate", "ellekit", "orion", "cephei", "libhooker", "substitute"]
        return known.contains { path.contains($0) } || (path.hasSuffix(".dylib") && !path.contains("libswift"))
    }

    private static func icon(info: [String: Any], source: Source) -> Data? {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                names += primary["CFBundleIconFiles"] as? [String] ?? []
                if let name = primary["CFBundleIconName"] as? String { names.append(name) }
            }
        }
        names += info["CFBundleIconFiles"] as? [String] ?? []
        if let name = info["CFBundleIconFile"] as? String { names.append(name) }
        if names.isEmpty { names = ["AppIcon", "Icon"] }
        // Largest top-level PNG whose name starts with a declared icon name.
        let pngs = source.files.filter { file in
            !file.path.contains("/") && file.path.lowercased().hasSuffix(".png") && names.contains { file.path.hasPrefix($0) }
        }
        guard let best = pngs.max(by: { $0.size < $1.size }), best.size < 4 << 20 else { return nil }
        return try? source.read(best.path, limit: Int(best.size))
    }

    /// -1, 0, 1 like strcmp for dotted versions.
    static func compareVersions(_ a: String, _ b: String) -> Int {
        let lhs = a.split(separator: ".").map { Int($0) ?? 0 }, rhs = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let x = i < lhs.count ? lhs[i] : 0, y = i < rhs.count ? rhs[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}
