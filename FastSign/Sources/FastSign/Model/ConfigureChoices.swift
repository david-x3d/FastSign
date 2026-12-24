import Foundation

/// The app's builds as people think of them: flavours (the tweak line, or the plain app), each with editions
/// told apart by what the uploader changed ("Bonus Tweaks · Drifty", "iOS 15+", "Not patched"), then by app
/// version and source when the names say nothing.
struct ConfigureChoices {
    struct Edition: Identifiable {
        /// The exact build the row installs: the selected upload when it belongs here, else a safe default.
        let build: CatalogueBuild
        var label: String
        let detail: String
        /// Cleaned name and tweak version, kept for catalogue version ordering.
        let nameLabel: NameCleaner.Label?
        /// Every upload in this row. More than one only when their full SHA-256 is valid and identical.
        let builds: [CatalogueBuild]
        var id: String { build.id }
        /// True when this row contains the exact upload FastSign marks as its pick.
        var isPick: Bool { builds.contains { $0.pickNote != nil } }
    }
    struct Flavour: Identifiable {
        let id: String
        /// The name on the card: "YTKACE" and "1.2.2" (nil when editions differ), or the app itself for the plain line.
        let name: String
        let version: String?
        var editions: [Edition]
        let detail: String
        /// FastSign's hand-picked build for this app lives in this flavour (keeps picked flavours first).
        var isPick: Bool = false
        /// FastSign's exact recommended edition in this flavour, if it has one.
        var recommended: Edition? { newest(editions.filter(\.isPick)) }
        /// Whether this is that exact edition, not just another build in the same flavour.
        func isRecommended(_ edition: Edition) -> Bool { recommended?.id == edition.id }
        /// True when any row carries more than one verified-identical download.
        var hasMultipleSources: Bool { editions.contains { $0.builds.count > 1 } }
        /// App versions, not uploads. With only one, how many copies of it there are.
        var versionCountLabel: String {
            let versions = Set(editions.map(\.build.version)).count
            if versions == 1, editions.count > 1 { return "\(editions.count) copies" }
            return versions == 1 ? "1 version" : "\(versions) versions"
        }
        /// The hand-picked edition when it runs here, else the newest runnable edition by catalogue version order.
        var best: Edition {
            let runnable = editions.filter { AppGroup.runsHere($0.build) }
            if let pick = newest(runnable.filter(\.isPick)) { return pick }
            if let newestRunnable = newest(runnable) { return newestRunnable }
            if let pick = newest(editions.filter(\.isPick)) { return pick }
            return newest(editions) ?? editions[0]
        }
        /// The newest edition this iPhone can run, else the newest by catalogue version order.
        var preferred: Edition { newest(editions.filter { AppGroup.runsHere($0.build) }) ?? newest(editions) ?? editions[0] }

        private static func system(_ build: CatalogueBuild) -> Int { namedSystem(build).flatMap { Int($0) } ?? .max }

        private func newest(_ list: [Edition]) -> Edition? {
            var result: Edition?
            for edition in list {
                if let best = result {
                    let ahead = AppGroup.fresher(edition.build, edition.nameLabel, than: best.build, best.nameLabel)
                    let behind = AppGroup.fresher(best.build, best.nameLabel, than: edition.build, edition.nameLabel)
                    // The same version, with one made for an older iOS: the ordinary one leaves nothing out.
                    if ahead || !behind && Self.system(edition.build) > Self.system(best.build) { result = edition }
                } else {
                    result = edition
                }
            }
            return result
        }
    }

    struct VersionSource: Identifiable {
        let build: CatalogueBuild
        let label: String
        let isCurrent: Bool
        var id: String { build.id }
    }
    struct TechnicalDetail: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }
    struct VersionRow: Identifiable {
        let edition: Edition
        let appVersion: String
        let tweakVersion: String?
        let marks: [String]
        let source: String?
        let age: String?
        let incompatibleOS: String?
        let size: String
        let isRecommended: Bool
        let isCurrent: Bool
        let sources: [VersionSource]
        let technical: [TechnicalDetail]
        var id: String { edition.build.id }
    }
    private struct Draft {
        var edition: Edition
        var baseMarks: [String]
        var compatibility: String?
        var extraMarks: [String]
        var sourceShown: Bool
        var age: String?
        var incompatibleOS: String?
        var size: String
        var appVersion: String
        var source: String
        var tweakVersion: String?
        var signature: String {
            [appVersion, tweakVersion ?? "", baseMarks.joined(separator: "|"), extraMarks.joined(separator: "|"),
             sourceShown ? source : "", age ?? "", incompatibleOS ?? "", size].joined(separator: "\t")
        }
        func shows(_ value: String) -> Bool {
            let key = value.lowercased()
            let fields = [appVersion, tweakVersion ?? "", age ?? "", incompatibleOS ?? "", size] + baseMarks + extraMarks
                + (sourceShown ? [source] : [])
            return fields.contains { $0.lowercased() == key }
        }
    }

    var flavours: [Flavour] = []
    var currentFlavour: Flavour?
    var currentEdition: Edition?
    var anyTweaks = false
    var plainOnly = false
    /// The exact selected build ID, kept stable through grouping and refreshes.
    let selectedID: String
    private let versionNow: Date

    var showsEditions: Bool {
        guard let flavour = currentFlavour else { return false }
        return flavour.editions.count > 1 || flavour.hasMultipleSources
    }

    init(ctx: AppPageContext, now: Date = .now) {
        let selected = ctx.build
        selectedID = selected.id
        versionNow = now
        let group = ctx.group
        var seen = Set<String>()
        var lines: [String: [CatalogueBuild]] = [:]
        var order: [String] = []
        var names: [String: NameCleaner.Label?] = [:]
        for build in group.builds {
            // Build IDs are the identity: uploader labels can repeat across distinct downloads.
            guard seen.insert(build.id).inserted else { continue }
            let label = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
            let line = label?.name.lowercased() ?? ""
            if lines[line] == nil { order.append(line); names[line] = label }
            lines[line, default: []].append(build)
            if !anyTweaks, !BuildTweaks(build).isEmpty { anyTweaks = true }
        }
        plainOnly = order == [""]

        for line in order {
            let builds = lines[line] ?? []
            let label = names[line] ?? nil
            // One tweak version across the flavour: it goes in the flavour's name. Several: each edition says its own.
            let versions = Set(builds.map { NameCleaner.label(rawName: $0.rawName, groupName: group.name, source: $0.sourceName)?.version ?? "" })
            let sharedVersion = versions.count == 1 ? label?.version : nil
            var grouped: [[CatalogueBuild]] = []
            var byHash: [String: Int] = [:]
            for build in builds {
                let hash = Self.validSHA256(build)
                if let hash, let existing = byHash[hash] {
                    grouped[existing].append(build)
                } else {
                    if let hash { byHash[hash] = grouped.count }
                    grouped.append([build])
                }
            }
            var editions = grouped.map { members -> Edition in
                let build = Self.representative(members, selectedID: selected.id)
                let own = NameCleaner.label(rawName: build.rawName, groupName: group.name, source: build.sourceName)
                var parts = Self.marks(build.rawName)
                if sharedVersion == nil, let version = own?.version { parts.insert(version, at: 0) }
                if plainOnly { parts.insert(build.version, at: 0) }
                let detail = [group.name + " " + build.version, Self.source(build), Fmt.age(build.date, now: now)]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                return Edition(build: build, label: parts.isEmpty ? "Standard" : parts.joined(separator: " · "),
                               detail: detail, nameLabel: own, builds: members)
            }
            // Same name twice: app version, source, iOS, date and build number tell them apart.
            // Distinct build IDs are never dropped, only given a unique label.
            let extras: [(CatalogueBuild) -> String] = [
                { $0.version },
                { Self.source($0) },
                { $0.minOS.map { "iOS \($0)+" } ?? "" },
                { Fmt.age($0.date, now: now) == nil ? "" : $0.date },
                { $0.facts?.build ?? "" },
            ]
            for extra in extras {
                let counts = Dictionary(grouping: editions, by: \.label).mapValues(\.count)
                for i in editions.indices where (counts[editions[i].label] ?? 0) > 1 {
                    let add = extra(editions[i].build)
                    if !add.isEmpty, !editions[i].label.contains(add) { editions[i].label += " · " + add }
                }
            }
            var usedLabels = Set<String>()
            for i in editions.indices {
                var value = editions[i].label
                if usedLabels.contains(value) {
                    let build = editions[i].build
                    let candidates = [build.minOS.map { "iOS \($0)+" }, Fmt.age(build.date, now: now) == nil ? nil : build.date, build.facts?.build,
                                      build.version, Self.source(build)].compactMap { $0 }.filter { !$0.isEmpty }
                    for add in candidates where !value.contains(add) {
                        let next = value + " · " + add
                        if !usedLabels.contains(next) { value = next; break }
                    }
                    let base = value
                    var n = 2
                    while usedLabels.contains(value) { value = "\(base) · \(n)"; n += 1 }
                }
                editions[i].label = value
                usedLabels.insert(value)
            }
            let name = label?.name ?? group.name
            let count = editions.count == 1 ? "1 edition" : "\(editions.count) editions"
            let detail = [count, editions.first.flatMap { Fmt.age($0.build.date, now: now) }]
                .compactMap { $0 }.joined(separator: " · ")
            var flavour = Flavour(id: line, name: name, version: label == nil ? nil : sharedVersion, editions: editions, detail: detail)
            flavour.isPick = builds.contains { $0.pickNote != nil }
            flavours.append(flavour)
            if let edition = editions.first(where: { $0.builds.contains { $0.id == selected.id } }) {
                currentFlavour = flavour
                currentEdition = edition
            }
        }
    }

    /// The edition the picker shows and picks for a card: the selected edition on the current flavour, else its recommended default.
    func displayedEdition(for flavour: Flavour) -> Edition {
        if flavour.id == currentFlavour?.id, let currentEdition { return currentEdition }
        return flavour.best
    }

    /// Whether the page's selected build is the exact recommended edition in its flavour.
    var currentIsRecommended: Bool {
        guard let currentFlavour, let currentEdition else { return false }
        return currentFlavour.isRecommended(currentEdition)
    }

    /// A full, valid SHA-256 is the only proof two uploads are the same file. Anything else stays separate.
    static func validSHA256(_ build: CatalogueBuild) -> String? {
        guard let raw = build.facts?.sha256, raw.count == 64 else { return nil }
        let hex = Set("0123456789abcdefABCDEF")
        guard raw.allSatisfy({ hex.contains($0) }) else { return nil }
        return raw.lowercased()
    }

    /// The exact selected upload wins, then a runnable pick, then any runnable copy, then the pick, then the first.
    static func representative(_ members: [CatalogueBuild], selectedID: String) -> CatalogueBuild {
        if let chosen = members.first(where: { $0.id == selectedID }) { return chosen }
        if let pick = members.first(where: { $0.pickNote != nil && AppGroup.runsHere($0) }) { return pick }
        if let runnable = members.first(where: { AppGroup.runsHere($0) }) { return runnable }
        if let pick = members.first(where: { $0.pickNote != nil }) { return pick }
        return members[0]
    }

    static func shortOS(_ os: String) -> String { os.hasSuffix(".0") ? String(os.dropLast(2)) : os }

    static func incompatibleRequirement(for build: CatalogueBuild) -> String? {
        guard let raw = build.minOS?.trimmingCharacters(in: .whitespaces), !raw.isEmpty, !AppGroup.runsHere(build) else { return nil }
        return "Needs iOS \(shortOS(raw))+"
    }

    static func isCompatibilityMark(_ mark: String) -> Bool {
        guard mark.hasPrefix("iOS "), mark.hasSuffix("+") else { return false }
        let digits = mark.dropFirst(4).dropLast()
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func technicalDetails(for edition: Edition) -> [TechnicalDetail] {
        let build = edition.build
        var items: [TechnicalDetail] = []
        func add(_ label: String, _ raw: String?) {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            items.append(TechnicalDetail(label: label, value: value))
        }
        add("App version", build.version)
        if let own = edition.nameLabel { add("Tweak", own.text) }
        add("Build number", build.facts?.build)
        add("Build ID", build.id)
        add("SHA-256", build.facts?.sha256)
        add("Source", build.sourceName)
        add("Size", build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil })
        add("Minimum iOS", build.minOS)
        add("Uploaded", build.date)
        add("Download URL", build.downloadURL.absoluteString)
        return items
    }

    static func sources(for edition: Edition, selectedID: String) -> [VersionSource] {
        let ordered = [edition.build] + edition.builds.filter { $0.id != edition.build.id }
        let bases = ordered.map { build -> String in
            let value = source(build).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? "Unknown" : value
        }
        var labels = bases
        let buckets = Dictionary(grouping: ordered.indices, by: { bases[$0].lowercased() })
        for indices in buckets.values where indices.count > 1 {
            for i in indices {
                let link = ordered[i].downloadURL
                var suffix = link.host() ?? ""
                if suffix.isEmpty { suffix = link.lastPathComponent }
                labels[i] = suffix.isEmpty ? "\(bases[i]) \(i + 1)" : "\(bases[i]) · \(suffix)"
            }
        }
        var used = Set<String>()
        for i in labels.indices {
            var value = labels[i]
            if used.contains(value.lowercased()) {
                let file = ordered[i].downloadURL.lastPathComponent
                let candidate = file.isEmpty ? value + " \(i + 1)" : value + " · " + file
                value = candidate
                var n = 2
                while used.contains(value.lowercased()) { value = "\(candidate) \(n)"; n += 1 }
                labels[i] = value
            }
            used.insert(value.lowercased())
        }
        return zip(ordered, labels).map { build, label in
            VersionSource(build: build, label: label, isCurrent: build.id == selectedID)
        }
    }

    /// One clean row per version group: app version and size first, then tweak version, marks, source only when
    /// it tells rows apart, and age. Compatible OS requirements stay hidden; only an incompatible one shows.
    func versionRows(for flavour: Flavour) -> [VersionRow] {
        var drafts: [Draft] = flavour.editions.map { edition in
            let build = edition.build
            let source = Self.source(build)
            let allMarks = Self.marks(build.rawName)
            let compatibility = allMarks.first { Self.isCompatibilityMark($0) }
            var meaningful = allMarks.filter { !Self.isCompatibilityMark($0) }
            if !source.isEmpty {
                meaningful = meaningful.filter { $0.caseInsensitiveCompare(source) != .orderedSame }
            }
            let version = edition.nameLabel?.version?.trimmingCharacters(in: .whitespaces)
            let app = build.version.trimmingCharacters(in: .whitespaces)
            let size = build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil } ?? ""
            return Draft(edition: edition, baseMarks: meaningful, compatibility: compatibility, extraMarks: [],
                         sourceShown: false, age: Fmt.age(build.date, now: versionNow),
                         incompatibleOS: Self.incompatibleRequirement(for: build),
                         size: size, appVersion: app.isEmpty ? "Unknown version" : app, source: source,
                         tweakVersion: (version?.isEmpty == false) ? version : nil)
        }

        for _ in 0..<12 {
            let groups = Dictionary(grouping: drafts.indices, by: { drafts[$0].signature })
            let collisions = groups.values.filter { $0.count > 1 }
            if collisions.isEmpty { break }
            var changed = false
            for indices in collisions {
                let kinds: [(Draft) -> String] = [
                    { $0.source },
                    { $0.compatibility ?? "" },
                    { draft in
                        let value = (draft.edition.build.facts?.build ?? "").trimmingCharacters(in: .whitespaces)
                        return value.isEmpty ? "" : "Build " + value
                    },
                    { $0.edition.build.downloadURL.host() ?? "" },
                    { $0.edition.build.downloadURL.lastPathComponent },
                    { draft in Self.validSHA256(draft.edition.build).map { String($0.prefix(8)) } ?? "" },
                    { $0.edition.build.id },
                ]
                var applied = false
                for (kindIndex, kind) in kinds.enumerated() {
                    let values = indices.map { kind(drafts[$0]).trimmingCharacters(in: .whitespaces) }
                    let nonEmpty = values.filter { !$0.isEmpty }
                    guard !nonEmpty.isEmpty else { continue }
                    guard Set(values.map { $0.lowercased() }).count > 1 else { continue }
                    var additions: [(Int, String)] = []
                    for (position, index) in indices.enumerated() {
                        let value = values[position]
                        guard !value.isEmpty else { continue }
                        if kindIndex == 0 {
                            if !drafts[index].sourceShown { additions.append((index, value)) }
                        } else if !drafts[index].shows(value) {
                            additions.append((index, value))
                        }
                    }
                    guard !additions.isEmpty else { continue }
                    for (index, value) in additions {
                        if kindIndex == 0 { drafts[index].sourceShown = true }
                        else { drafts[index].extraMarks.append(value) }
                    }
                    applied = true
                    changed = true
                    break
                }
                if !applied {
                    for (position, index) in indices.enumerated() {
                        let value = "Option \(position + 1)"
                        if !drafts[index].shows(value) { drafts[index].extraMarks.append(value) }
                    }
                    changed = true
                }
            }
            if !changed { break }
        }

        return drafts.map { draft in
            let edition = draft.edition
            return VersionRow(edition: edition, appVersion: draft.appVersion, tweakVersion: draft.tweakVersion,
                              marks: draft.baseMarks + draft.extraMarks,
                              source: draft.sourceShown && !draft.source.isEmpty ? draft.source : nil,
                              age: draft.age, incompatibleOS: draft.incompatibleOS, size: draft.size,
                              isRecommended: flavour.isRecommended(edition),
                              isCurrent: edition.builds.contains { $0.id == selectedID },
                              sources: Self.sources(for: edition, selectedID: selectedID),
                              technical: Self.technicalDetails(for: edition))
        }
    }

    /// One app version in the list: the copy to install, and any others by how they differ from it.
    struct VersionGroup: Identifiable {
        struct Copy: Identifiable {
            let row: VersionRow
            /// "For iOS 16", "Without FLEXing", "From ipavault".
            var title: String
            var detail: String
            var id: String { row.id }
        }
        let lead: VersionRow
        let leadDetail: String
        let copies: [Copy]
        var id: String { lead.appVersion }
        var holdsCurrent: Bool { copies.contains { $0.row.isCurrent } }
        var copiesLabel: String { copies.count == 1 ? "1 other copy" : "\(copies.count) other copies" }
    }

    /// The versions, newest app version first, each led by the copy the picker would choose of it.
    func versionGroups(for flavour: Flavour) -> [VersionGroup] {
        var order: [String] = []
        var byVersion: [String: [VersionRow]] = [:]
        for row in versionRows(for: flavour) {
            if byVersion[row.appVersion] == nil { order.append(row.appVersion) }
            byVersion[row.appVersion, default: []].append(row)
        }
        // Not by upload: an old version posted again yesterday isn't the newest.
        order = order.enumerated().sorted { a, b in
            let compared = VersionOrder.compare(a.element, b.element)
            return compared != 0 ? compared > 0 : a.offset < b.offset
        }.map(\.element)
        return order.map { version in
            let rows = byVersion[version] ?? []
            var same = flavour
            same.editions = rows.map(\.edition)
            let best = same.best.id
            let lead = rows.first { $0.edition.id == best } ?? rows[0]
            let leadMarks = Self.marks(lead.edition.build.rawName).filter {
                !Self.isCompatibilityMark($0) && $0.caseInsensitiveCompare(Self.source(lead.edition.build)) != .orderedSame
            }
            let detail = [lead.tweakVersion].compactMap { $0 } + leadMarks + [Self.source(lead.edition.build), lead.age ?? ""]
            var copies = rows.filter { $0.id != lead.id }.map { row -> VersionGroup.Copy in
                let build = row.edition.build
                let source = Self.source(build)
                let parts = Self.differences(row.edition, from: lead.edition, tweak: flavour.name)
                var title = parts.prefix(2).joined(separator: ", ")
                var rest = Array(parts.dropFirst(2))
                if title.isEmpty {
                    title = source.isEmpty || source == Self.source(lead.edition.build) ? "Another copy" : "From \(source)"
                }
                if !source.isEmpty, !title.hasSuffix(source) { rest.append(source) }
                if let age = row.age, age != lead.age { rest.append(age) }
                return .init(row: row, title: title, detail: rest.joined(separator: " \u{00B7} "))
            }
            // Two that still read alike get what versionRows found to tell them apart (a build number, a host).
            func alike() -> [[Int]] {
                Dictionary(grouping: copies.indices) { "\(copies[$0].title)\t\(copies[$0].detail)\t\(copies[$0].row.size)" }
                    .values.filter { $0.count > 1 }
            }
            for i in alike().joined() {
                let told = (copies[i].title + copies[i].detail).lowercased()
                let extra = copies[i].row.marks.filter { !told.contains($0.lowercased()) }
                copies[i].detail = ([copies[i].detail].filter { !$0.isEmpty } + extra).joined(separator: " \u{00B7} ")
            }
            for same in alike() {
                for (n, i) in same.sorted().enumerated() { copies[i].title += " \(n + 1)" }
            }
            return VersionGroup(lead: lead, leadDetail: detail.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "), copies: copies)
        }
    }

    /// What sets a copy apart from the one listed above it, most telling first. Empty when nothing known does.
    static func differences(_ edition: Edition, from lead: Edition, tweak: String) -> [String] {
        let build = edition.build, other = lead.build
        var parts: [String] = []
        if let version = edition.nameLabel?.version, !version.isEmpty, version != lead.nameLabel?.version {
            parts.append("\(tweak) \(version)")
        }
        let system = namedSystem(build)
        if let system, system != namedSystem(other) { parts.append("for iOS \(system)") }
        if isCutDown(build), !isCutDown(other) { parts.append("no extensions") }
        if let mine = build.facts?.tweaks, let theirs = other.facts?.tweaks {
            func missing(_ a: [String], from b: [String]) -> [String] {
                let have = Set(b.map { $0.lowercased() })
                return a.filter { !have.contains($0.lowercased()) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
            func listed(_ names: [String]) -> String { names.count > 2 ? "\(names.count) tweaks" : names.joined(separator: " and ") }
            let without = missing(theirs, from: mine), adds = missing(mine, from: theirs)
            if !without.isEmpty { parts.append("without \(listed(without))") }
            if !adds.isEmpty { parts.append("adds \(listed(adds))") }
        }
        let theirMarks = marks(other.rawName)
        for mark in marks(build.rawName) where !theirMarks.contains(mark) && !isCompatibilityMark(mark) && mark != "No plugins" {
            if mark.caseInsensitiveCompare(source(build)) == .orderedSame { continue }
            // A count of tweaks says it better.
            if mark == "Bonus Tweaks", build.facts?.tweaks != nil, other.facts?.tweaks != nil { continue }
            parts.append(mark == "Patched" || mark == "Not patched" || mark == "Bonus Tweaks" ? mark.lowercased() : mark)
        }
        // Its lowest iOS, when that's all there is to go on: a lower one doesn't mean it was made for it.
        if parts.count < 2, system == nil, let mine = minimum(build), let theirs = minimum(other), mine != theirs {
            parts.append("works from iOS \(mine)")
        }
        if parts.isEmpty, theirMarks.contains("Patched"), !marks(build.rawName).contains("Not patched") { parts.append("not marked as patched") }
        // Uploaders post some apps twice, under the old name and the new one ("Twitter", "X").
        if parts.isEmpty {
            let mine = NameCleaner.base(build.rawName), theirs = NameCleaner.base(other.rawName)
            let names = [mine, theirs].map { $0.lowercased() }
            if names[0] != names[1], !names.contains(tweak.lowercased()), !names.contains(""), mine.count <= 20 { parts.append("named \(mine)") }
        }
        // A tweak's own name keeps its spelling; everything else starts the line.
        if let first = parts.first, !first.hasPrefix(tweak) { parts[0] = first.prefix(1).uppercased() + first.dropFirst() }
        return parts
    }

    /// The iOS an uploader says a copy is for: "RyukGram (iOS 15)".
    static func namedSystem(_ build: CatalogueBuild) -> String? {
        let text = build.rawName
        guard let range = text.range(of: #"(?i)(?<![a-z])ios ?\d{2}(?![\d.])"#, options: .regularExpression) else { return nil }
        return String(text[range].filter(\.isNumber))
    }

    private static func minimum(_ build: CatalogueBuild) -> String? {
        build.minOS?.split(separator: ".").first.map(String.init)
    }

    private static func isCutDown(_ build: CatalogueBuild) -> Bool {
        build.rawName.range(of: #"(?i)(?<![a-z])no[ ._-]?(?:plugins?|extensions?)(?![a-z])"#, options: .regularExpression) != nil
    }

    /// FastSign's pick first, then the freshest few (anything from the last week, four to six of them, and the
    /// current one always); the rest wait behind "Show older builds".
    func split(now: Date = .now, calendar: Calendar = .current) -> (recent: [Flavour], older: [Flavour]) {
        let pick = flavours.filter(\.isPick)
        let rest = flavours.filter { !$0.isPick }
        let cutoff = calendar.date(byAdding: .day, value: -7, to: now).map { date -> String in
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_GB_POSIX")
            return formatter.string(from: date)
        } ?? ""
        let fresh = rest.filter { ($0.editions.first?.build.date ?? "") >= cutoff }.count
        let keep = min(max(fresh, 4), 6)
        var recent = pick + rest.prefix(keep)
        var older = Array(rest.dropFirst(keep))
        if let current = currentFlavour?.id, older.contains(where: { $0.id == current }) {
            if older.count == 2 {
                // Folding the remaining hidden entry must not move the current one past it.
                recent += older
                older = []
            } else if let i = older.firstIndex(where: { $0.id == current }) {
                recent.append(older.remove(at: i))
                if older.count == 1 { recent += older; older = [] }
            }
        } else if older.count == 1 {
            recent += older
            older = []
        }
        return (recent, older)
    }

    /// What an uploader changed, from the raw title.
    static func marks(_ raw: String) -> [String] {
        let text = raw.lowercased()
        var parts: [String] = []
        if text.contains("bonus") { parts.append("Bonus Tweaks") }
        if text.contains("not patched") { parts.append("Not patched") } else if text.contains("patched") { parts.append("Patched") }
        if text.contains("no plugins") { parts.append("No plugins") }
        if let range = text.range(of: #"ios\s?\d+\+"#, options: .regularExpression) {
            let digits = text[range].filter(\.isNumber)
            parts.append("iOS \(digits)+")
        }
        for (key, name) in [("drifty", "Drifty"), ("mrdrvt", "mrdrvt99"), ("itzzace", "itzzace")] where text.contains(key) {
            parts.append(name)
        }
        if text.contains("ipavault"), !parts.contains("Patched"), !parts.contains("Not patched") { parts.append("IPAVault") }
        return parts
    }

    static func source(_ build: CatalogueBuild) -> String {
        build.sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? build.sourceName
    }
}
