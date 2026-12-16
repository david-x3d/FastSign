import SwiftUI
import Observation

// MARK: - Category shelves

/// One feed category: its label and its apps, ranked by how many builds the catalogue has for them.
/// Worked out off the main actor with the groups.
struct CategoryShelf: Identifiable, Hashable, Sendable {
    let id: String              // feed slug ("social")
    let label: String           // "Social"
    let ranked: [String]        // group keys, most builds first
    var count: Int { ranked.count }
    var countText: String { "\(count.formatted()) \(count == 1 ? "app" : "apps")" }

    /// One SF Symbol per feed slug. Outline in the index, filled when selected (symbolVariant), so every
    /// symbol here must have a .fill twin. Not the 2x2 grid for tools: that is the Discover tab's own symbol.
    var symbol: String {
        switch id {
        case "social": "person.2"
        case "video-music": "play.rectangle"
        case "photo-editing": "camera"
        case "games": "gamecontroller"
        case "health-fitness": "heart"
        case "learning": "graduationcap"
        case "tools": "wrench.and.screwdriver"
        default: "app"
        }
    }

    /// At 19 pt medium the cap and the crossed tools carry more ink than the other symbols, so they're scaled down
    /// to read as one size. The cap's board outweighs its tassel, so it sits half a point lower to look centred.
    var symbolScale: CGFloat {
        switch id {
        case "learning": 0.9
        case "tools": 0.94
        default: 1
        }
    }
    var symbolNudge: CGFloat { id == "learning" ? 0.5 : 0 }

    nonisolated static func shelves(labels: [[String]], groups: [String: AppGroup]) -> [CategoryShelf] {
        guard !labels.isEmpty else { return [] }
        var bySlug: [String: [AppGroup]] = [:]
        var weight: [String: Int] = [:]
        for group in groups.values {
            weight[group.id] = popularity(group)
            // The category most of the app's builds carry (feed builds only; other sources have none).
            var votes: [String: Int] = [:]
            for build in group.builds {
                if let category = build.facts?.category { votes[category, default: 0] += 1 }
            }
            guard let slug = votes.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key else { continue }
            bySlug[slug, default: []].append(group)
        }
        return labels.compactMap { pair in
            guard pair.count >= 2 else { return nil }
            let apps = (bySlug[pair[0]] ?? []).sorted {
                let a = weight[$0.id] ?? 0, b = weight[$1.id] ?? 0
                return a != b ? a > b : $0.name < $1.name
            }
            return CategoryShelf(id: pair[0], label: pair[1], ranked: apps.map(\.id))
        }
    }
}

extension CategoryShelf {
    /// How many builds the app has. Some uploaders reuse one bundle ID for hundreds of unrelated games
    /// (com.karbinstoree: 291 builds under 288 different names); when nearly every build has its own name, the
    /// group isn't one app, so it ranks by its most common name alone. Tweaked builds of one app (YouTube: 175
    /// builds, 93 names) stay well under that line.
    nonisolated static func popularity(_ group: AppGroup) -> Int {
        var names: [String: Int] = [:]
        for build in group.builds { names[(build.displayName ?? build.rawName).lowercased(), default: 0] += 1 }
        let count = group.builds.count
        guard count >= 8, Double(names.count) > Double(count) * 0.8 else { return count }
        return names.values.max() ?? count
    }
}

extension CatalogueStore {
    func shelf(_ slug: String) -> CategoryShelf? { categories.first { $0.id == slug } }

    func apps(in shelf: CategoryShelf, from: Int = 0, limit: Int = .max) -> [AppGroup] {
        guard from < shelf.ranked.count else { return [] }
        let end = limit >= shelf.ranked.count - from ? shelf.ranked.count : from + limit
        return shelf.ranked[from..<end].compactMap { group(for: $0) }
    }

    /// A cover's top three, or nil until the whole catalogue is grouped. On launch the feed index paints Discover
    /// before the cached catalogue is decoded and grouped, and the shelves are then built from only the picks,
    /// latest and trending apps: covers showed two wrong apps and "2 apps", then swapped to the real three.
    func coverApps(in shelf: CategoryShelf) -> [AppGroup]? {
        groupsComplete ? apps(in: shelf, limit: 3) : nil
    }

    /// Tabs: every category when there are 7 or fewer, else the 7 biggest in feed order (the rest live in the
    /// title menu only).
    var tabShelves: [CategoryShelf] {
        guard categories.count > 7 else { return categories }
        let keep = Set(categories.sorted { $0.count > $1.count }.prefix(7).map(\.id))
        return categories.filter { keep.contains($0.id) }
    }

    /// Changes whenever any category's top three icons change.
    var moodKey: String {
        categories.map { shelf in
            shelf.id + ":" + apps(in: shelf, limit: 3).map { $0.iconURL?.absoluteString ?? "" }.joined(separator: ",")
        }
        .joined(separator: "|")
    }

    /// Moods only once the full catalogue is in: the top three of a partial catalogue aren't the real top three.
    func updateMoods() async {
        guard fullyLoaded else { return }
        for shelf in categories {
            await MoodStore.shared.update(slug: shelf.id, icons: apps(in: shelf, limit: 3).compactMap(\.iconURL))
        }
    }
}

// MARK: - Mood colours

/// A category's mood: OKLCH hues taken from its top apps' icons. Lightness and chroma are fixed, so every cover
/// is the same depth of dark whatever the icons are, and settles into #0a0a0a.
struct Mood: Codable, Hashable, Sendable {
    var hue: Double             // lead, degrees
    var accent: Double          // second hue for the far corner

    var base: RGB { OKLCH.rgb(l: 0.185, c: 0.03, h: hue) }
    var lead: RGB { OKLCH.rgb(l: 0.33, c: 0.08, h: hue) }
    var core: RGB { OKLCH.rgb(l: 0.38, c: 0.09, h: hue) }
    var far: RGB { OKLCH.rgb(l: 0.25, c: 0.06, h: accent) }

    struct RGB: Hashable, Sendable {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
    }

    /// Hues that turn brown or olive at cover lightness (orange through yellow to yellow-green, OKLCH 40 to
    /// 146; Duolingo's green, 138, comes out olive). Never used for a cover.
    static func isMuddy(_ h: Double) -> Bool { (40...146).contains(h) }

    /// Brick reds (22 to 40, YouTube's red is 29) read brown when darkened: lean them to crimson.
    static func settle(_ h: Double) -> Double? {
        if isMuddy(h) { return nil }
        return (22..<40).contains(h) ? 18 : h
    }

    /// Before the icons load: a fixed hue per known slug (close to what their icons give), else one from the slug.
    static func fallback(_ slug: String) -> Mood {
        let table: [String: (Double, Double)] = [
            "social": (350, 18), "video-music": (18, 350), "photo-editing": (310, 280), "games": (285, 250),
            "health-fitness": (195, 160), "learning": (160, 195), "tools": (250, 220),
        ]
        if let known = table[slug] { return Mood(hue: known.0, accent: known.1) }
        // FNV-1a, so an unknown slug keeps its hue from launch to launch.
        var hash: UInt32 = 2166136261
        for byte in slug.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        var hue = Double(hash % 360)
        if isMuddy(hue) { hue += 90 }
        return Mood(hue: hue, accent: (hue + 330).truncatingRemainder(dividingBy: 360))
    }

    /// From the top icons' palettes, in rank order: the first saturated hue that won't go muddy leads, the next
    /// distinct one is the accent. Grey and black icons (X, TikTok) don't vote.
    static func from(_ palettes: [IconPalette], slug: String) -> Mood {
        let hues = palettes.compactMap { palette -> Double? in
            let lch = OKLCH.from(palette.dominant)
            guard lch.c > 0.06 else { return nil }
            return settle(lch.h)
        }
        guard let lead = hues.first else { return fallback(slug) }
        // Neighbouring hues only (20 to 70 degrees away): a far-apart pair (Spotify green, YouTube red) blends
        // through brown where the two glows meet.
        let accent = hues.dropFirst().first { (20...70).contains(angle(lead, $0)) } ?? {
            let up = (lead + 35).truncatingRemainder(dividingBy: 360)
            return settle(up) ?? settle((lead + 325).truncatingRemainder(dividingBy: 360)) ?? lead
        }()
        return Mood(hue: lead, accent: accent)
    }

    private static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }
}

enum OKLCH {
    static func rgb(l: Double, c: Double, h: Double) -> Mood.RGB {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let L = l_ * l_ * l_, M = m_ * m_ * m_, S = s_ * s_ * s_
        func enc(_ x: Double) -> Double {
            let v = max(0, min(1, x))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return Mood.RGB(r: enc(4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S),
                        g: enc(-1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S),
                        b: enc(-0.0041960863 * L - 0.7034186147 * M + 1.7076147010 * S))
    }

    static func from(_ c: IconPalette.RGB) -> (l: Double, c: Double, h: Double) {
        func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let r = lin(c.r), g = lin(c.g), b = lin(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        var h = atan2(B, A) * 180 / .pi
        if h < 0 { h += 360 }
        return (L, hypot(A, B), h)
    }
}

/// Moods per category, worked out once from the top three icons and kept in Caches, so a later launch paints
/// the real tint straight away. Recomputed only when a category's top icons change.
@MainActor
@Observable
final class MoodStore {
    static let shared = MoodStore()

    private struct Saved: Codable { var mood: Mood; var icons: String }
    private var saved: [String: Saved] = Disk.load([String: Saved].self, "moods-3.json", in: .caches) ?? [:]
    @ObservationIgnored private var working = Set<String>()

    func mood(_ slug: String) -> Mood { saved[slug]?.mood ?? Mood.fallback(slug) }

    func update(slug: String, icons: [URL]) async {
        let key = icons.map(\.absoluteString).joined(separator: " ")
        guard !icons.isEmpty, saved[slug]?.icons != key, !working.contains(slug) else { return }
        working.insert(slug)
        defer { working.remove(slug) }
        var palettes: [IconPalette] = []
        for url in icons {
            if let palette = await IconStore.shared.palette(url) { palettes.append(palette) }
        }
        // Only remember a mood when every icon arrived: a partial set would be cached as if it were final.
        guard palettes.count == icons.count else { return }
        let mood = Mood.from(palettes, slug: slug)
        withAnimation(Theme.smooth) { saved[slug] = Saved(mood: mood, icons: key) }
        Disk.save(saved, "moods-3.json", in: .caches)
    }
}
