import Foundation

// Customise and Install a Copy: the engine pieces that need no UI. Pure where possible, so tools/engine-linux checks
// them without a certificate.

/// Bundle ID and version rules for the Customise editor.
enum CustomiseRules {
    /// Apple's rule for CFBundleIdentifier: letters, numbers, hyphens and dots, at least two parts, no empty part.
    static func isValidBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 155, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else { return false }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "." }
    }

    /// CFBundleShortVersionString: one to four dot-separated numbers ("21.50.4").
    static func isValidVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), version.count <= 24 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }
}

/// Install a Copy: a distinct name and a bundle ID nobody else uses.
enum CopyNaming {
    /// The name to sign a reinstall with, nil for the app's own. A remembered name wins. Without one, the name the
    /// installed copy goes by is kept when it differs from `original`, what the app is called uncustomised.
    static func reinstall(remembered: String?, installed: String, original: String?) -> String? {
        remembered ?? (installed == original ? nil : installed)
    }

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

/// Which of the profile's App Groups each app owns, per team, persistent, so two apps (or an app and its copy) never
/// end up sharing a container by accident. Each final bundle ID keeps the groups it was given, a new app takes free
/// ones, and a copy is never handed its original's.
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
        var owners: [String: String] = [:]
        for (bundle, map) in (teams[team] ?? [:]).sorted(by: { $0.key < $1.key }) {
            for group in map.values where owners[group] == nil { owners[group] = bundle }
        }
        return owners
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
        var result = Allocation()
        let app = finalID.lowercased(), original = originalID.lowercased()
        let explicit = profileGroups.filter { !$0.contains("*") }
        let patterns = profileGroups.filter { $0.contains("*") }
        var mine = (teams[team]?[app] ?? [:]).filter { explicit.contains($0.value) }
        var owners = owners(team: team)
        for (group, owner) in owners where owner == app && !mine.values.contains(group) { owners[group] = nil }
        var used = Set<String>()
        for group in Set(appGroups).sorted() {
            if explicit.contains(group) || patterns.contains(where: { Entitlements.matches(pattern: $0, value: group) }) {
                result.map[group] = group
                continue
            }
            if let had = mine[group], !used.contains(had) {
                result.map[group] = had
                used.insert(had)
                result.log.append("App Group \(group) -> \(had) (kept).")
                continue
            }
            if let free = explicit.first(where: { owners[$0] == nil && !used.contains($0) }) {
                result.map[group] = free
                mine[group] = free
                owners[free] = app
                used.insert(free)
                result.log.append("App Group \(group) -> \(free).")
                continue
            }
            // Out of groups: share the least shared one, never the copy's original's.
            let counts = Dictionary(grouping: (teams[team] ?? [:]).flatMap { $0.value.values }, by: { $0 }).mapValues(\.count)
            let candidates = explicit.filter { !used.contains($0) && owners[$0] != original && owners[$0] != app }
            let rank = { (group: String) in (counts[group] ?? 0, explicit.firstIndex(of: group)!) }
            if let pick = candidates.min(by: { rank($0) < rank($1) }) {
                result.map[group] = pick
                mine[group] = pick
                used.insert(pick)
                if let other = owners[pick], !result.sharesWith.contains(other) { result.sharesWith.append(other) }
                result.log.append("App Group \(group) -> \(pick), shared with \(owners[pick] ?? "another app"): the profile has no free group.")
            } else {
                result.dropped.append(group)
                result.log.append("Dropped App Group \(group): the profile has no group left for it.")
            }
        }
        if !mine.isEmpty { teams[team, default: [:]][app] = mine }
        return result
    }
}

/// The localised names. Every `*.lproj/InfoPlist.strings` (and an `InfoPlist.loctable`) that names the app gets
/// CFBundleDisplayName set to the new name, in its own format, so non-English phones show the rename too.
enum LocalizedNames {
    @discardableResult
    static func rename(app: URL, to name: String) throws -> [String] {
        var log: [String] = []
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
        let files = items.filter { $0.pathExtension == "lproj" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { (url: $0.appendingPathComponent("InfoPlist.strings"), rel: $0.lastPathComponent + "/InfoPlist.strings") }
            .filter { fm.fileExists(atPath: $0.url.path) }
        // Big apps have a hundred languages, each its own file.
        for (file, renamed) in zip(files, concurrently(files.count) { try renameStrings(files[$0].url, file: files[$0].rel, name: name) }) {
            if try renamed.get() { log.append("\(file.rel): CFBundleDisplayName -> \(name)") }
        }
        let table = app.appendingPathComponent("InfoPlist.loctable")
        if fm.fileExists(atPath: table.path) {
            try InfoPlistEditor.edit(table, file: "InfoPlist.loctable") { languages in
                var changed = false
                for (lang, value) in languages {
                    guard var strings = value as? [String: Any], strings["CFBundleDisplayName"] != nil || strings["CFBundleName"] != nil,
                          strings["CFBundleDisplayName"] as? String != name else { continue }
                    strings["CFBundleDisplayName"] = name
                    languages[lang] = strings
                    changed = true
                }
                if changed { log.append("InfoPlist.loctable: CFBundleDisplayName -> \(name)") }
                return changed
            }
        }
        return log
    }

    /// `body` for 0..<count on every core, results in order.
    private static func concurrently<T: Sendable>(_ count: Int, _ body: @Sendable (Int) throws -> T) -> [Result<T, Error>] {
        [Result<T, Error>?](unsafeUninitializedCapacity: count) { buffer, filled in
            buffer.initialize(repeating: nil)
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: count) { index in slots[index] = Result { try body(index) } }
            filled = count
        }.map { $0! }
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
    static func text(_ strings: [String: String], utf16: Bool) -> Data {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        let body = strings.keys.sorted().map { "\(quoted($0)) = \(quoted(strings[$0]!));" }.joined(separator: "\n") + "\n"
        guard utf16 else { return Data(body.utf8) }
        var out = Data([0xFF, 0xFE])
        for unit in body.utf16 { out.append(UInt8(unit & 0xFF)); out.append(UInt8(unit >> 8)) }
        return out
    }
}
