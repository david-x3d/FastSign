import Foundation

// Customise and Install a Copy (F21, I2, I4-I9): the engine pieces that need no UI. Pure where possible, so
// tools/engine-linux checks them without a certificate.

/// Bundle ID and version rules for the Customise editor.
enum CustomiseRules {
    /// Apple's rule for CFBundleIdentifier: letters, numbers, hyphens and dots, at least two parts, no empty part.
    static func isValidBundleID(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 155, !s.hasPrefix("."), !s.hasSuffix("."), !s.contains("..") else { return false }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return s.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "." }
    }

    /// CFBundleShortVersionString: one to four dot-separated numbers ("21.50.4").
    static func isValidVersion(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), s.count <= 24 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }
}

/// Install a Copy: a distinct name and a bundle ID nobody else uses.
enum CopyNaming {
    /// The first free "<id>.N" / "<name> N" pair, N from 2. `taken` holds bundle IDs already in use (any case):
    /// library records, installed apps, FastSign itself.
    static func next(bundleID: String, name: String, taken: Set<String>) -> (bundleID: String, name: String) {
        let used = Set(taken.map { $0.lowercased() })
        for n in 2...99 {
            let id = "\(bundleID).\(n)"
            if !used.contains(id.lowercased()), CustomiseRules.isValidBundleID(id) { return (id, "\(name) \(n)") }
        }
        let tail = String(UUID().uuidString.prefix(6)).lowercased()
        return ("\(bundleID).c\(tail)", "\(name) \(tail.uppercased())")
    }
}

/// A picked icon, saved by Customise as loose PNGs (no asset catalogue needed). InfoPlistEditor copies these into
/// the app and points CFBundleIcons / CFBundleIcons~ipad at them.
enum CustomIcon {
    /// File name, pixel size. iPhone 60 pt @2x and @3x; iPad 76 pt @2x and 83.5 pt @2x (iPad Pro).
    static let files: [(name: String, pixels: Int)] = [
        ("FSIcon60x60@2x.png", 120),
        ("FSIcon60x60@3x.png", 180),
        ("FSIcon76x76@2x~ipad.png", 152),
        ("FSIcon83.5x83.5@2x~ipad.png", 167),
    ]
    /// The base names iOS looks up (it adds @2x, @3x and ~ipad itself).
    static let phoneNames = ["FSIcon60x60"]
    static let padNames = ["FSIcon60x60", "FSIcon76x76", "FSIcon83.5x83.5"]
    /// A 180 px copy for FastSign's own screens (Library, Customise).
    static let preview = "preview.png"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FastSign/Icons", isDirectory: true)
    }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// True when every file the app needs is there.
    static func isComplete(_ folder: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
    }
}

/// I2: which of the profile's App Groups each app owns, per team, persistent. Before this, groups mapped by index,
/// so every app's first group became the profile's `group.<hash>.1` and two apps (or an app and its copy) shared
/// one container. Now each final bundle ID keeps the groups it was given, a new app takes free ones, and a copy is
/// never handed its original's.
struct AppGroupLedger: Codable, Equatable, Sendable {
    /// team -> final bundle ID (lower-cased) -> the app's own group -> the profile group it was given.
    var teams: [String: [String: [String: String]]] = [:]

    init() {}

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FastSign/app-groups.json")
    }

    static func load() -> AppGroupLedger {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AppGroupLedger.self, from: $0) } ?? AppGroupLedger()
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }

    /// Who owns each profile group on this team.
    func owners(team: String) -> [String: String] {
        var out: [String: String] = [:]
        for (bundle, map) in (teams[team] ?? [:]).sorted(by: { $0.key < $1.key }) {
            for g in map.values where out[g] == nil { out[g] = bundle }
        }
        return out
    }

    struct Allocation: Equatable {
        var map: [String: String] = [:]          // app's group -> profile group
        var log: [String] = []
        /// Bundle IDs this app now shares a container with (the profile ran out of groups).
        var sharesWith: [String] = []
        var dropped: [String] = []
    }

    /// Gives `appGroups` (the app's own IDs, any order) profile groups for `finalID`, and records them.
    /// - groups the profile grants as they are (its own team's app) keep their ID;
    /// - groups this bundle ID was given before keep that profile group;
    /// - the rest take the first group nobody owns, in the profile's order;
    /// - when none is free, the least shared group not owned by the copy's original, with a note; else dropped.
    mutating func allocate(appGroups: [String], profileGroups: [String], team: String, finalID: String,
                           originalID: String) -> Allocation {
        var a = Allocation()
        let me = finalID.lowercased(), original = originalID.lowercased()
        let explicit = profileGroups.filter { !$0.contains("*") }
        let patterns = profileGroups.filter { $0.contains("*") }
        var mine = (teams[team]?[me] ?? [:]).filter { explicit.contains($0.value) }
        var owners = owners(team: team)
        for (k, v) in owners where v == me && !mine.values.contains(k) { owners[k] = nil }
        var used = Set<String>()
        for g in Set(appGroups).sorted() {
            if explicit.contains(g) || patterns.contains(where: { Entitlements.matches(pattern: $0, value: g) }) {
                a.map[g] = g
                continue
            }
            if let had = mine[g], !used.contains(had) {
                a.map[g] = had
                used.insert(had)
                a.log.append("App Group \(g) -> \(had) (kept).")
                continue
            }
            if let free = explicit.first(where: { owners[$0] == nil && !used.contains($0) }) {
                a.map[g] = free
                mine[g] = free
                owners[free] = me
                used.insert(free)
                a.log.append("App Group \(g) -> \(free).")
                continue
            }
            // Out of groups: share the least shared one, never the copy's original's.
            let counts = Dictionary(grouping: (teams[team] ?? [:]).flatMap { $0.value.values }, by: { $0 }).mapValues(\.count)
            let candidates = explicit.filter { !used.contains($0) && owners[$0] != original && owners[$0] != me }
            if let pick = candidates.min(by: { (counts[$0] ?? 0, explicit.firstIndex(of: $0)!) < (counts[$1] ?? 0, explicit.firstIndex(of: $1)!) }) {
                a.map[g] = pick
                mine[g] = pick
                used.insert(pick)
                if let other = owners[pick], !a.sharesWith.contains(other) { a.sharesWith.append(other) }
                a.log.append("App Group \(g) -> \(pick), shared with \(owners[pick] ?? "another app"): the profile has no free group.")
            } else {
                a.dropped.append(g)
                a.log.append("Dropped App Group \(g): the profile has no group left for it.")
            }
        }
        if !mine.isEmpty { teams[team, default: [:]][me] = mine }
        return a
    }
}

/// I8: the localised names. Every `*.lproj/InfoPlist.strings` (and an `InfoPlist.loctable`) that names the app gets
/// CFBundleDisplayName set to the new name, in its own format, so non-English phones show the rename too.
enum LocalizedNames {
    @discardableResult
    static func rename(app: URL, to name: String) throws -> [String] {
        var log: [String] = []
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
        for dir in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where dir.pathExtension == "lproj" {
            let url = dir.appendingPathComponent("InfoPlist.strings")
            guard fm.fileExists(atPath: url.path) else { continue }
            let rel = dir.lastPathComponent + "/InfoPlist.strings"
            if try renameStrings(url, file: rel, name: name) { log.append("\(rel): CFBundleDisplayName -> \(name)") }
        }
        let table = app.appendingPathComponent("InfoPlist.loctable")
        if fm.fileExists(atPath: table.path) {
            try InfoPlistEditor.edit(table, file: "InfoPlist.loctable") { d in
                var changed = false
                for (lang, v) in d {
                    guard var strings = v as? [String: Any], strings["CFBundleDisplayName"] != nil || strings["CFBundleName"] != nil,
                          strings["CFBundleDisplayName"] as? String != name else { continue }
                    strings["CFBundleDisplayName"] = name
                    d[lang] = strings
                    changed = true
                }
                if changed { log.append("InfoPlist.loctable: CFBundleDisplayName -> \(name)") }
                return changed
            }
        }
        return log
    }

    /// One strings file: binary and XML plists stay what they are; the text format is written back as text in its
    /// own encoding (UTF-16 with a BOM, or UTF-8). Files that don't name the app are left alone.
    static func renameStrings(_ url: URL, file: String, name: String) throws -> Bool {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw InfoPlistEditor.Failure(file: file, reason: "Couldn't read the strings file")
        }
        var format = PropertyListSerialization.PropertyListFormat.openStep
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
              var dict = obj as? [String: Any] else {
            // Not readable as strings: leave it rather than fail the install over a translation.
            return false
        }
        guard dict["CFBundleDisplayName"] != nil || dict["CFBundleName"] != nil,
              dict["CFBundleDisplayName"] as? String != name else { return false }
        dict["CFBundleDisplayName"] = name
        let out: Data
        if format == .binary || format == .xml {
            do { out = try PropertyListSerialization.data(fromPropertyList: dict, format: format, options: 0) } catch {
                throw InfoPlistEditor.Failure(file: file, reason: "Couldn't encode the strings file")
            }
        } else {
            out = text(dict.compactMapValues { $0 as? String }, utf16: data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]))
        }
        do { try out.write(to: url, options: .atomic) } catch {
            throw InfoPlistEditor.Failure(file: file, reason: "Couldn't write the strings file (storage full?)")
        }
        return true
    }

    /// `"key" = "value";` lines, keys sorted, quotes, backslashes and newlines escaped.
    static func text(_ d: [String: String], utf16: Bool) -> Data {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        let body = d.keys.sorted().map { "\(q($0)) = \(q(d[$0]!));" }.joined(separator: "\n") + "\n"
        guard utf16 else { return Data(body.utf8) }
        var out = Data([0xFF, 0xFE])
        for u in body.utf16 { out.append(UInt8(u & 0xFF)); out.append(UInt8(u >> 8)) }
        return out
    }
}
