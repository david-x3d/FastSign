import Foundation

/// Tweaked IPAs that would fail on a stock iPhone, fixed or refused before signing:
///   1. arm64e.old: fat arm64e slices without the pointer-auth ABI bit are marked current (LiveContainer/Feather fix).
///   2. Jailbreak load paths (/Library/..., /var/jb/..., /usr/lib/libsubstrate.dylib, ...) that the IPA itself
///      carries are pointed at the bundled copy (@rpath/X.framework/X, @executable_path/x.dylib). Main-app code only.
///   3. A main executable without an rpath to Frameworks gets `@executable_path/Frameworks` when a load needs it.
///   4. A non-weak jailbreak load with no copy inside the IPA is refused: dyld would kill the app at launch.
///   5. The original Cydia Substrate (crashes on iOS 26, F#384) is swapped for ElleKit when FastSign ships one,
///      otherwise the user gets a calm note.
/// Edits only ever touch load-command tables (MachOEdit); a header without room is refused, naming the file.
enum TweakFixer {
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
        /// Relative paths whose headers changed.
        var changed: [String] = []
    }

    static let elleKitInstallName = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"

    /// The ElleKit build FastSign ships, if any (`ElleKit/CydiaSubstrate` in the app bundle). Not shipped yet: the
    /// swap stays off until it is.
    static func bundledElleKit() -> URL? {
        #if os(iOS)
        return Bundle.main.url(forResource: "CydiaSubstrate", withExtension: nil, subdirectory: "ElleKit")
        #else
        return nil
        #endif
    }

    // MARK: Paths

    /// Known jailbreak libraries that live in /usr/lib on a jailbroken device and nowhere on a stock one.
    static let jailbreakLibs = ["libsubstrate", "libsubstitute", "libhooker", "librocketbootstrap", "libmryipc",
                                "libellekit", "libblackjack", "libcephei", "libcrashreport", "libactivator",
                                "libapplist", "libcolorpicker", "libsparkapplist", "libgcuniversal"]

    /// The rootful form of a jailbreak-only load path, or nil when it isn't one.
    static func jailbreakPath(_ path: String) -> String? {
        for prefix in ["/private/var/jb", "/var/jb", "/private/preboot/jb"] where path.hasPrefix(prefix + "/") {
            return String(path.dropFirst(prefix.count))
        }
        if path.hasPrefix("/Library/") || path.hasPrefix("/usr/local/lib/") || path.hasPrefix("/usr/lib/TweakInject/") {
            return path
        }
        if path.hasPrefix("/usr/lib/") {
            let name = (path as NSString).lastPathComponent.lowercased()
            if jailbreakLibs.contains(where: { name.hasPrefix($0) }) { return path }
        }
        return nil
    }

    /// `a/b/../c` to `a/c`; nil when it climbs out of the app.
    static func normalise(_ path: String) -> String? {
        var out: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if out.isEmpty { return nil }; out.removeLast(); continue }
            out.append(part)
        }
        return out.joined(separator: "/")
    }

    static func dirname(_ rel: String) -> String {
        guard let i = rel.lastIndex(of: "/") else { return "" }
        return String(rel[..<i])
    }

    static func join(_ dir: String, _ rest: String) -> String { dir.isEmpty ? rest : dir + "/" + rest }

    /// Code that runs in the app's own process: not inside a nested .app or .appex.
    static func isMainScope(_ rel: String) -> Bool {
        !rel.split(separator: "/").dropLast().contains { $0.hasSuffix(".appex") || $0.hasSuffix(".app") }
    }

    // MARK: Run

    static func run(app: URL, remove: [String], elleKit: URL? = nil) throws -> Report {
        var report = Report()
        let removed = { (rel: String) in remove.contains { rel == $0 || rel.hasPrefix($0 + "/") } }

        // Every Mach-O that will be signed, headers only.
        var files: [String: MachOEdit.File] = [:]
        for (rel, kind) in FileTree.list(app.path) where kind == .file && !removed(rel) {
            let ext = (rel as NSString).pathExtension.lowercased()
            guard ext.isEmpty || ext == "dylib" || ext == "so" else { continue }
            let url = app.appendingPathComponent(rel)
            guard MachOEdit.looksLikeMachO(url), let f = MachOEdit.read(url) else { continue }
            files[rel] = f
        }
        let rels = files.keys.sorted()
        let mainScope = rels.filter(isMainScope)

        // 1. arm64e.old.
        for rel in rels where MachOEdit.fixLegacyArm64e(&files[rel]!) {
            report.log.append("Tweak fix: marked the arm64e slice of \(rel) as current ABI (arm64e.old, iOS 26).")
        }

        // Where a jailbreak path's library sits in the IPA, preferring Frameworks/ and the app's root.
        func locate(_ path: String) -> String? {
            func find(_ suffix: String) -> String? {
                let hits = mainScope.filter { $0 == suffix || $0.hasSuffix("/" + suffix) }
                return hits.first { $0 == "Frameworks/" + suffix } ?? hits.first { $0 == suffix } ?? hits.first
            }
            let parts = path.split(separator: "/").map(String.init)
            var want: [String] = []
            if let fw = parts.lastIndex(where: { $0.hasSuffix(".framework") }), let bin = parts.last {
                want.append(parts[fw] + "/" + bin)
            } else if let name = parts.last {
                want.append(name)
            }
            // libsubstrate.dylib is CydiaSubstrate under another name on every jailbreak.
            if want.contains(where: { $0.hasPrefix("libsubstrate") }) { want.append("CydiaSubstrate.framework/CydiaSubstrate") }
            if want.contains("CydiaSubstrate.framework/CydiaSubstrate") { want.append("libsubstrate.dylib") }
            for w in want { if let hit = find(w) { return hit } }
            return nil
        }
        func reference(_ rel: String) -> String {
            rel.hasPrefix("Frameworks/") ? "@rpath/" + rel.dropFirst("Frameworks/".count) : "@executable_path/" + rel
        }
        func refuseRoom(_ rel: String, _ e: Error) -> Refusal {
            let name = (rel as NSString).lastPathComponent
            return Refusal(title: "Couldn't prepare the app",
                           reason: "\(name) needs a small fix to run on a stock device, but there's no room inside it for the change. The tweak needs rebuilding.",
                           action: "Choose another file", detail: "\(rel): \(e)")
        }

        // 2. Jailbreak paths that the IPA can satisfy.
        for rel in mainScope {
            let loads = Set(files[rel]!.slices.flatMap { $0.loads.map(\.name) }).sorted()
            for path in loads where jailbreakPath(path) != nil {
                guard let target = locate(jailbreakPath(path)!), target != rel else { continue }
                let new = reference(target)
                do { try MachOEdit.rewriteLoad(&files[rel]!, from: path, to: new) } catch { throw refuseRoom(rel, error) }
                report.log.append("Tweak fix: \(rel) loads \(path); pointed it at the bundled \(target) (\(new)).")
            }
        }

        // 3 and 4. Walk what the main executable loads, as dyld would.
        let info = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let exe = info["CFBundleExecutable"] as? String ?? ""
        var missing: [(loader: String, path: String)] = []
        var needRpath = false
        let realApp = app.resolvingSymlinksInPath().path
        func canonical(_ rel: String) -> String? {
            let p = app.appendingPathComponent(rel).resolvingSymlinksInPath().path
            guard p.hasPrefix(realApp + "/") else { return nil }
            let r = String(p.dropFirst(realApp.count + 1))
            return files[r] != nil ? r : nil
        }
        var visited: Set<String> = []
        if files[exe] != nil {
            func expand(_ rpath: String, declaredBy rel: String) -> String? {
                if rpath.hasPrefix("@executable_path/") || rpath == "@executable_path" {
                    return normalise(String(rpath.dropFirst("@executable_path".count)))
                }
                if rpath.hasPrefix("@loader_path/") || rpath == "@loader_path" {
                    return normalise(join(dirname(rel), String(rpath.dropFirst("@loader_path".count))))
                }
                return nil
            }
            func walk(_ rel: String, _ stack: [String]) {
                guard visited.insert(rel).inserted, let s = files[rel]?.primary else { return }
                let stack = stack + s.rpaths.compactMap { expand($0, declaredBy: rel) }
                for (path, weak) in s.loads {
                    var hit: String?
                    if path.hasPrefix("@executable_path/") {
                        hit = normalise(String(path.dropFirst("@executable_path/".count))).flatMap(canonical)
                    } else if path.hasPrefix("@loader_path/") {
                        hit = normalise(join(dirname(rel), String(path.dropFirst("@loader_path/".count)))).flatMap(canonical)
                    } else if path.hasPrefix("@rpath/") {
                        let rest = String(path.dropFirst("@rpath/".count))
                        hit = stack.lazy.compactMap { normalise(join($0, rest)).flatMap(canonical) }.first
                        if hit == nil, let f = normalise("Frameworks/" + rest).flatMap(canonical), isMainScope(rel) {
                            needRpath = true
                            hit = f
                        }
                        // dyld also takes an image already loaded under that install name.
                        if hit == nil { hit = mainScope.first { files[$0]?.primary?.installName == path } }
                    } else if path.hasPrefix("/") {
                        if jailbreakPath(path) != nil, !weak { missing.append((rel, path)) }
                        continue
                    }
                    if let hit { walk(hit, stack) }
                    else if path.hasPrefix("@rpath/libswift") { continue }   // the OS's Swift runtime (/usr/lib/swift)
                    else if !weak { report.log.append("Tweak check: \(rel) loads \(path), which FastSign can't find in the app.") }
                }
            }
            walk(exe, [])
            if needRpath {
                do { try MachOEdit.addRpath(&files[exe]!, "@executable_path/Frameworks") } catch { throw refuseRoom(exe, error) }
                report.log.append("Tweak fix: added the rpath @executable_path/Frameworks to \(exe).")
            }
        }
        if let first = missing.first {
            let lib = ((first.path as NSString).lastPathComponent as NSString).deletingPathExtension
            let loader = ((first.loader as NSString).lastPathComponent as NSString).deletingPathExtension
            let who = first.loader == exe ? "This app" : loader
            throw Refusal(title: "This app needs a jailbreak",
                          reason: "\(who) needs \(lib), which only exists on jailbroken devices and isn't inside this IPA, so the app would close as soon as it opens.",
                          action: "Choose another file",
                          detail: missing.map { "\($0.loader) -> \($0.path)" }.joined(separator: "; "))
        }

        // 5. The original Cydia Substrate or Substitute (absolute install name; ElleKit's is @rpath), when loaded.
        let legacy = mainScope.filter { rel in
            guard visited.contains(rel), let id = files[rel]?.primary?.installName else { return false }
            let n = (id as NSString).lastPathComponent.lowercased()
            return id.hasPrefix("/") && (n == "cydiasubstrate" || n.hasPrefix("libsubstrate") || n.hasPrefix("libsubstitute"))
        }
        var swapped: [String] = []
        if let elleKit, MachOEdit.read(elleKit) != nil {
            for rel in legacy where rel.hasSuffix("CydiaSubstrate.framework/CydiaSubstrate") {
                let url = app.appendingPathComponent(rel)
                do {
                    let tmp = url.deletingLastPathComponent().appendingPathComponent(".ellekit-\(UUID().uuidString)")
                    try FileManager.default.copyItem(at: elleKit, to: tmp)
                    guard var f = MachOEdit.read(tmp) else { throw MachOEdit.Failure(reason: "the ElleKit copy can't be read") }
                    try MachOEdit.setInstallName(&f, to: elleKitInstallName)
                    try MachOEdit.write(f, to: tmp)
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                    files[rel] = MachOEdit.read(url)
                    swapped.append(rel)
                    report.log.append("Tweak fix: replaced the original Cydia Substrate at \(rel) with ElleKit (iOS 26).")
                } catch {
                    throw Refusal(title: "Couldn't prepare the app", reason: "Swapping in ElleKit failed. Your storage may be full.",
                                  action: "Try Again", detail: "\(rel): \(error)")
                }
            }
        }
        let left = legacy.filter { !swapped.contains($0) }
        if !left.isEmpty {
            report.log.append("Tweak check: original Cydia Substrate or Substitute in " + left.joined(separator: ", "))
            let what = left.allSatisfy { $0.lowercased().contains("substitute") } ? "Substitute" : "Cydia Substrate"
            report.notes.append("This app bundles an old version of \(what), which closes the app on launch on iOS 26 and later. If that happens, look for a version of the tweak made with ElleKit.")
        }

        // Write every changed header.
        for rel in rels where !swapped.contains(rel) {
            guard let f = files[rel], f.dirty else { continue }
            do { try MachOEdit.write(f, to: app.appendingPathComponent(rel)) } catch {
                throw Refusal(title: "Couldn't prepare the app", reason: "Writing a fix into \((rel as NSString).lastPathComponent) failed. Your storage may be full.",
                              action: "Free up space", detail: "\(rel): \(error)")
            }
            report.changed.append(rel)
        }
        report.changed += swapped
        return report
    }
}
