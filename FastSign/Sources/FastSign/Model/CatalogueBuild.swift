import Foundation

/// One downloadable build from any source (FastSign catalogue or an AltStore-format repo). Its fields live in one shared
/// object, copied when a copy is changed: the same builds sit in many lists at once (a source, its page, their groups,
/// search), and a big source has hundreds of thousands of them.
struct CatalogueBuild: Hashable, Identifiable, Sendable {
    struct Fields: Codable, Hashable, Sendable {
        var rawName: String
        var bundleID: String
        var developer: String
        var version: String
        var date: String
        var size: Int64?
        var minOS: String?
        var iconURL: URL?
        var downloadURL: URL
        var sourceName: String
        var sourceURL: URL?
        var appURL: URL?
        var pickNote: String?
        var feedID: String?
        var displayName: String?
        var facts: BuildFacts?
        var sourceID: String?
        var canonicalAppID: String?
        var listedBundleID: String?
        var note: String?
        var overview: String?
        var about: String?
        var peeked: PeekedFiles?
    }

    /// Written only while one build holds it (`own`), so sharing it between threads is safe.
    private final class Box: @unchecked Sendable {
        var fields: Fields
        /// Where a user-added source describes this build, in the source's own file.
        let words: SourceWords?
        init(_ fields: Fields, _ words: SourceWords?) { self.fields = fields; self.words = words }
    }
    private var box: Box

    private mutating func own() {
        if !isKnownUniquelyReferenced(&box) { box = Box(box.fields, box.words) }
    }

    /// The feed's stable build id when known, else the download URL (hosted feed links rotate daily).
    var id: String { box.fields.feedID ?? box.fields.downloadURL.absoluteString }
    var rawName: String { get { box.fields.rawName } set { own(); box.fields.rawName = newValue } }
    /// The ID inside the IPA when the feed knows it, else the listing's. It's what the build installs as, so what is
    /// installed, customised or copied goes by this one.
    var bundleID: String { get { box.fields.bundleID } set { own(); box.fields.bundleID = newValue } }
    var developer: String { get { box.fields.developer } set { own(); box.fields.developer = newValue } }
    var version: String { get { box.fields.version } set { own(); box.fields.version = newValue } }
    /// yyyy-MM-dd when known
    var date: String { get { box.fields.date } set { own(); box.fields.date = newValue } }
    var size: Int64? { get { box.fields.size } set { own(); box.fields.size = newValue } }
    var minOS: String? { get { box.fields.minOS } set { own(); box.fields.minOS = newValue } }
    var iconURL: URL? { get { box.fields.iconURL } set { own(); box.fields.iconURL = newValue } }
    var downloadURL: URL { get { box.fields.downloadURL } set { own(); box.fields.downloadURL = newValue } }
    /// repo label shown to people ("TubeVault")
    var sourceName: String { get { box.fields.sourceName } set { own(); box.fields.sourceName = newValue } }
    var sourceURL: URL? { get { box.fields.sourceURL } set { own(); box.fields.sourceURL = newValue } }
    /// fastsign.dev/app/<id> when known
    var appURL: URL? { get { box.fields.appURL } set { own(); box.fields.appURL = newValue } }
    var pickNote: String? { get { box.fields.pickNote } set { own(); box.fields.pickNote = newValue } }
    // FastSign app feed only.
    var feedID: String? { get { box.fields.feedID } set { own(); box.fields.feedID = newValue } }
    /// the app's real name, decided server-side
    var displayName: String? { get { box.fields.displayName } set { own(); box.fields.displayName = newValue } }
    /// from the IPA itself, before download
    var facts: BuildFacts? { get { box.fields.facts } set { own(); box.fields.facts = newValue } }
    /// The user-added source this build came from (SourceRecord.id); nil for FastSign's own catalogue.
    var sourceID: String? { get { box.fields.sourceID } set { own(); box.fields.sourceID = newValue } }
    /// Canonical app bundle ID from catalogue identity, when it differs from the listed bundleID.
    var canonicalAppID: String? { get { box.fields.canonicalAppID } set { own(); box.fields.canonicalAppID = newValue } }
    /// The listing's bundle ID when the IPA has another. Repos list some builds under a different app's ID.
    var listedBundleID: String? { get { box.fields.listedBundleID } set { own(); box.fields.listedBundleID = newValue } }
    /// What this build adds, in its uploader's words (cleaned): the feed's `desc`, a source version's notes. A source's
    /// are read from its file when something asks (SourceWords).
    var note: String? { get { box.fields.note ?? box.words?.note } set { own(); box.fields.note = newValue } }
    /// Optional unified FastSign overview for this build (replaces About + This build when set by the feed).
    var overview: String? { get { box.fields.overview } set { own(); box.fields.overview = newValue } }
    /// What the app is, as a user-added source describes it (its subtitle or the opening of its description).
    /// FastSign's own catalogue keeps this per app instead (the app list, AppAbout).
    var about: String? { get { box.fields.about ?? box.words?.about } set { own(); box.fields.about = newValue } }
    /// What is inside a build from a user-added source, from a look at the file's listing. nil until then.
    var peeked: PeekedFiles? { get { box.fields.peeked } set { own(); box.fields.peeked = newValue } }

    init(rawName: String, bundleID: String, developer: String, version: String, date: String, size: Int64? = nil,
         minOS: String? = nil, iconURL: URL? = nil, downloadURL: URL, sourceName: String, sourceURL: URL? = nil,
         appURL: URL? = nil, pickNote: String? = nil, feedID: String? = nil, displayName: String? = nil,
         facts: BuildFacts? = nil, sourceID: String? = nil, canonicalAppID: String? = nil, listedBundleID: String? = nil,
         note: String? = nil, overview: String? = nil, about: String? = nil, peeked: PeekedFiles? = nil,
         words: SourceWords? = nil) {
        box = Box(Fields(rawName: rawName, bundleID: bundleID, developer: developer, version: version, date: date, size: size,
                         minOS: minOS, iconURL: iconURL, downloadURL: downloadURL, sourceName: sourceName, sourceURL: sourceURL,
                         appURL: appURL, pickNote: pickNote, feedID: feedID, displayName: displayName, facts: facts,
                         sourceID: sourceID, canonicalAppID: canonicalAppID, listedBundleID: listedBundleID, note: note,
                         overview: overview, about: about, peeked: peeked), words)
    }

    static func == (a: CatalogueBuild, b: CatalogueBuild) -> Bool {
        a.box === b.box || (a.box.fields == b.box.fields && a.box.words == b.box.words)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var groupKey: String { (canonicalAppID ?? listedID).lowercased() }
    var listedID: String { listedBundleID ?? bundleID }

    /// The feed files this build under another app than its listing names, and hasn't seen the IPA's own ID yet:
    /// `bundleID` can be a different app's, or a fork's own.
    var bundleIDInDoubt: Bool {
        guard let canonicalAppID, facts?.ipaBundleID == nil, facts?.inspected != true else { return false }
        return canonicalAppID.caseInsensitiveCompare(bundleID) != .orderedSame
    }

    /// Pre-flight input from feed facts, so checks run before the download. nil until the server has looked
    /// inside the IPA. The engine inspects the real file again after download.
    var inspection: AppInspection? {
        guard let facts, let encrypted = facts.encrypted else { return nil }
        return AppInspection(name: displayName ?? rawName, bundleID: facts.ipaBundleID ?? bundleID, version: version,
                             build: facts.build ?? "", minimumOS: minOS ?? "", sizeBytes: facts.unpacked ?? size ?? 0,
                             encrypted: encrypted, injectedLibraries: facts.injected ?? [],
                             extensions: facts.extensions ?? [], iconPNG: nil)
    }
}

/// What a look at a file's own listing found, without downloading it (SourcePeek).
struct PeekedFiles: Codable, Hashable, Sendable {
    /// The libraries inside. nil when its host wouldn't show them.
    var names: [String]?
    /// The file isn't there any more.
    var isGone = false
}

extension CatalogueBuild: Codable {
    init(from decoder: Decoder) throws { box = Box(try Fields(from: decoder), nil) }

    /// Saved with its source's words written out: the source's file can change or go.
    func encode(to encoder: Encoder) throws {
        var fields = box.fields
        if box.words != nil { (fields.note, fields.about) = (note, about) }
        try fields.encode(to: encoder)
    }
}

extension CatalogueBuild {
    /// Its main tweaks (TweakLine), nil while nobody has looked inside.
    var tweakLine: String? {
        if let facts, facts.inspected || facts.tweaks != nil || facts.injected != nil {
            return TweakLine.of(tweaks: facts.tweaks, injected: facts.injected, tweakIds: facts.tweakIds, title: rawName)
        }
        return peeked?.names.map { TweakLine.of(injected: $0, title: rawName) }
    }

    /// From one of the user's sources, and its host wouldn't show what is inside: only its title says what it is.
    var isUnchecked: Bool { sourceID != nil && facts == nil && peeked.map { $0.names == nil && !$0.isGone } == true }
}

/// What the server learnt by reading the IPA itself. nil = unknown.
struct BuildFacts: Codable, Hashable, Sendable {
    var build: String?
    var ipaBundleID: String?
    var sha256: String?
    var encrypted: Bool?
    var arm64e: Bool?
    var inspected = false         // the full inspection ran, so empty lists below mean "none"
    var injected: [String]?
    var tweaks: [String]?
    var tweakIds: [String: String]?
    var extensions: [String]?     // appex names
    var hasWatchApp: Bool?
    var hasAppClip: Bool?
    var unpacked: Int64?
    var category: String?
    var deviceFamily: [Int]?
    var capabilities: [String]?
    var suggestCertificateID: Bool? = nil

    /// Everything injected, as an installed copy's record keeps it (InstalledApp.inside). nil when not known.
    var inside: [String]? {
        guard inspected || tweaks != nil || injected != nil else { return nil }
        guard let injected else { return tweaks ?? [] }
        // A file name that several forks share only counts as a file: as a tweak's name it says nothing (TweakLine.of).
        return injected + (tweaks ?? []).filter { TweakLibrary.forkIDsByFilename[TweakLibrary.key($0)] == nil }
    }
}
