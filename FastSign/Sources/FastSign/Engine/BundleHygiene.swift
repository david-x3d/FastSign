import Foundation

/// Bundle clean-up on the unpacked app, in Swift so zsign only ever sees bundles it can sign.
/// - .dSYM folders are debug symbols, never code to sign: removed.
/// - A framework whose code file is missing, empty or isn't a Mach-O could never load: removed and listed. An extension whose
///   code file is missing, empty or isn't a Mach-O is removed; a .bundle is kept as resources; in the app itself
///   damaged code is refused.
/// - An extension, nested app or XPC service without an Info.plist can't be installed: removed and listed. A
///   framework holding code without an Info.plist is refused in plain English.
/// - Nested .app and .appex bundles missing CFBundleVersion, CFBundleShortVersionString or a name get the main app's
///   values, because installd rejects the whole app otherwise.
/// - Leftovers of old signatures are removed: anything but CodeResources in a _CodeSignature folder, and a CodeResources
///   or _MASReceipt at the top of a code bundle. zsign would seal them, but iOS never counts them, so it reads the seal
///   as a deleted file and refuses the app.
enum BundleHygiene {
    struct Refusal: Error, CustomStringConvertible {
        var title: String
        var reason: String
        var action: String
        var detail: String
        var description: String { detail }
    }

    struct Report {
        var log: [String] = []
        var notes: [String] = []
        var removed: [String] = []
    }

    private static func isCode(_ url: URL) -> Bool {
        MachOEdit.fileSize(url) > 0 && ZS.isMachO(url)
    }

    private static func plist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func name(_ rel: String) -> String { (rel as NSString).lastPathComponent }

    private static func declaredExecutable(_ bundle: URL) -> String? {
        guard let exe = plist(bundle.appendingPathComponent("Info.plist"))?["CFBundleExecutable"] as? String,
              !exe.isEmpty else { return nil }
        return exe
    }

    /// The bundle's declared executable `exe` when that file exists but is empty or isn't a Mach-O.
    private static func broken(_ exe: String?, in bundle: URL) -> String? {
        guard let exe else { return nil }
        let url = bundle.appendingPathComponent(exe)
        return FileManager.default.fileExists(atPath: url.path) && !isCode(url) ? exe : nil
    }

    /// Before the plan: removes what can't be signed and refuses what can't be fixed.
    static func clean(app: URL) throws -> Report {
        var report = Report()
        let fm = FileManager.default
        // Watch apps never go along, so nothing about them is worth a word.
        let dirs = FileTree.list(app.path).filter { file in
            file.kind == .dir && !FlashSigner.watch.contains { file.rel == $0 || file.rel.hasPrefix($0 + "/") }
        }.map(\.rel)
        var gone: [String] = []
        let isGone = { (rel: String) in gone.contains { rel == $0 || rel.hasPrefix($0 + "/") } }
        func remove(_ rel: String) throws {
            do { try fm.removeItem(at: app.appendingPathComponent(rel)) } catch {
                throw Refusal(title: "Couldn't prepare the app", reason: "FastSign couldn't remove \(name(rel)) from the app.",
                              action: "Try Again", detail: "\(rel): \(error)")
            }
            gone.append(rel)
            report.removed.append(rel)
        }

        // The main executable first: nothing else matters if the app itself has no code.
        if let exe = broken(declaredExecutable(app), in: app) {
            throw Refusal(title: "This app is damaged", reason: "The app's main code file is empty or isn't an iOS app, so it can't open.",
                          action: "Choose another file", detail: "main executable \(exe) is empty or not Mach-O")
        }

        // Every bundle that gets a seal of its own. Links aren't followed, so a dangling CodeResources link is found too.
        let sealed = [""] + dirs.filter { rel in
            switch (rel as NSString).pathExtension.lowercased() {
            case "app", "appex", "framework", "xpc", "xctest": return true
            case "bundle":
                let url = app.appendingPathComponent(rel)
                return declaredExecutable(url).map { isCode(url.appendingPathComponent($0)) } ?? false
            default: return false
            }
        }.map { $0 + "/" }
        for prefix in sealed {
            for file in ["CodeResources", "_MASReceipt", "_CodeSignature"] {
                guard let type = (try? fm.attributesOfItem(atPath: app.appendingPathComponent(prefix + file).path))?[.type] as? FileAttributeType,
                      file != "_CodeSignature" || type != .typeDirectory else { continue }
                try remove(prefix + file)
                report.log.append("Removed \(prefix)\(file): left over from an old signature.")
            }
        }

        for rel in dirs.sorted() where !isGone(rel) {
            let url = app.appendingPathComponent(rel)
            let bundleName = name(rel)
            if bundleName == "_CodeSignature" {
                let left = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != "CodeResources" }.sorted()
                for file in left {
                    try remove(rel + "/" + file)
                    report.log.append("Removed \(rel)/\(file): left over from an old signature.")
                }
                continue
            }
            let ext = (bundleName as NSString).pathExtension.lowercased()
            if ext == "dsym" {
                try remove(rel)
                report.log.append("Removed \(rel): debug symbols, not code.")
                continue
            }
            let hasInfo = fm.fileExists(atPath: url.appendingPathComponent("Info.plist").path)
            if ["appex", "app", "xpc"].contains(ext) {
                let declared = hasInfo ? declaredExecutable(url) : nil
                if !hasInfo {
                    try remove(rel)
                    report.log.append("Removed \(rel): no Info.plist.")
                    report.notes.append("Removed \(bundleName) from the app: it has no Info.plist, so iOS would refuse to install the whole app.")
                } else if let exe = broken(declared, in: url) {
                    try remove(rel)
                    report.log.append("Removed \(rel): its executable \(exe) is empty or not Mach-O.")
                    report.notes.append("Removed \(bundleName) from the app: its code file is empty or damaged, so it could never run.")
                } else if let exe = declared, !fm.fileExists(atPath: url.appendingPathComponent(exe).path) {
                    try remove(rel)
                    report.log.append("Removed \(rel): its executable \(exe) is missing.")
                    report.notes.append("Removed \(bundleName) from the app: its code file is missing, so it could never run.")
                }
                continue
            }
            if ext == "framework" || ext == "bundle" {
                if !hasInfo {
                    // zsign skips resource-only frameworks; one that carries its binary but no Info.plist can't load.
                    let bin = url.appendingPathComponent((bundleName as NSString).deletingPathExtension)
                    if ext == "framework", fm.fileExists(atPath: bin.path), isCode(bin) {
                        throw Refusal(title: "This app is damaged",
                                      reason: "\(bundleName) inside the app has no Info.plist, so iOS can't load it. The IPA was put together incorrectly.",
                                      action: "Choose another file", detail: "\(rel): code without Info.plist")
                    }
                } else if ext == "framework", let exe = broken(declaredExecutable(url), in: url) {
                    try remove(rel)
                    report.log.append("Removed \(rel): its executable \(exe) is empty or not Mach-O.")
                    report.notes.append("Removed \(bundleName) from the app: its code file is empty or isn't code, so it could never load.")
                } else if ext == "framework", let exe = declaredExecutable(url), !fm.fileExists(atPath: url.appendingPathComponent(exe).path) {
                    try remove(rel)
                    report.log.append("Removed \(rel): its executable \(exe) is missing.")
                    report.notes.append("Removed \(bundleName) from the app: its code file is missing, so it could never load.")
                }
            }
        }
        return report
    }

    /// An extension that came with a provisioning profile gets the one it is signed with now: the old one names another
    /// team. One without a profile stays without, as the app's own covers it.
    static func replaceProfiles(app: URL, remove: [String], profile: Data) throws -> [String] {
        var log: [String] = []
        let removed = { (rel: String) in remove.contains { rel == $0 || rel.hasPrefix($0 + "/") } }
        for (rel, kind) in FileTree.list(app.path).sorted(by: { $0.rel < $1.rel }) where kind == .dir && !removed(rel) {
            guard ["appex", "app", "xpc"].contains((rel as NSString).pathExtension.lowercased()) else { continue }
            let url = app.appendingPathComponent(rel).appendingPathComponent("embedded.mobileprovision")
            guard FileManager.default.fileExists(atPath: url.path), (try? Data(contentsOf: url)) != profile else { continue }
            do { try profile.write(to: url) } catch {
                throw Refusal(title: "Couldn't prepare the app", reason: "FastSign couldn't replace the old profile in \(name(rel)).",
                              action: "Try Again", detail: "\(rel): \(error)")
            }
            log.append("\(rel): replaced the provisioning profile it came with.")
        }
        return log
    }

    /// After the plan: version keys and a name for every kept nested .app and .appex.
    static func fillVersions(app: URL, remove: [String]) throws -> [String] {
        var log: [String] = []
        let main = plist(app.appendingPathComponent("Info.plist")) ?? [:]
        let removed = { (rel: String) in remove.contains { rel == $0 || rel.hasPrefix($0 + "/") } }
        for (rel, kind) in FileTree.list(app.path).sorted(by: { $0.rel < $1.rel }) where kind == .dir && !removed(rel) {
            let bundleName = name(rel)
            guard bundleName.hasSuffix(".appex") || bundleName.hasSuffix(".app") else { continue }
            let url = app.appendingPathComponent(rel).appendingPathComponent("Info.plist")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            var added: [String] = []
            try InfoPlistEditor.edit(url, file: rel + "/Info.plist") { info in
                for key in ["CFBundleVersion", "CFBundleShortVersionString"] where info[key] == nil {
                    if let value = main[key] as? String { info[key] = value; added.append(key) }
                }
                if info["CFBundleName"] == nil && info["CFBundleDisplayName"] == nil {
                    info["CFBundleName"] = (bundleName as NSString).deletingPathExtension
                    added.append("CFBundleName")
                }
                return !added.isEmpty
            }
            if !added.isEmpty { log.append("Filled \(added.joined(separator: ", ")) in \(rel) from the app.") }
        }
        return log
    }
}
