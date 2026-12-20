import SwiftUI

// App page redesign experiments (2026-12-19): five ways to make the build choice and its tweaks the point of
// the page. DEBUG `-FSPageStyle shelf|menu|list|find|grid`; release builds keep the current page.

enum AppPageStyle: String {
    case current, shelf, menu, list, find, grid
    // Whole-page concepts (Views/AppPage/Concepts): each draws everything under the navigation bar.
    case stage, configure, deck, index, sheet

    var isConcept: Bool { [.stage, .configure, .deck, .index, .sheet].contains(self) }

    static var chosen: AppPageStyle {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSPageStyle"), let style = AppPageStyle(rawValue: raw) { return style }
        return .configure   // the debug build tries Configure on every app page (2026-12-19)
        #else
        return .current
        #endif
    }
}

// MARK: - Tweaks of a build

extension TweakLibrary {
    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }

    static let byKey: [String: TweakInfo] = {
        var map: [String: TweakInfo] = [:]
        for entry in entries { for key in entry.keys where map[key] == nil { map[key] = entry } }
        return map
    }()
}

/// What one build carries: the tweaks people care about (most common first), and how many sideloading fixes.
struct BuildTweaks: Hashable {
    var shown: [TweakInfo] = []
    var fixes = 0

    init(_ build: CatalogueBuild) {
        var seen = Set<String>()
        for name in build.facts?.tweaks ?? [] {
            let key = TweakLibrary.key(name)
            guard !key.isEmpty else { continue }
            if let info = TweakLibrary.byKey[key] {
                if seen.insert(info.id).inserted { shown.append(info) }
            } else if TweakLibrary.fixes.contains(key) {
                fixes += 1
            } else if !TweakLibrary.hidden.contains(key), seen.insert(key).inserted {
                shown.append(TweakInfo(id: key, name: name, summary: "", features: [], author: "", link: "",
                                       symbol: "puzzlepiece.extension", rank: 9_999, keys: [key]))
            }
        }
        shown.sort { $0.rank < $1.rank }
    }

    var isEmpty: Bool { shown.isEmpty }
}

extension AppGroup {
    /// Every distinct build, the current one included, in the group's order (newest first).
    func allDistinctBuilds() -> [CatalogueBuild] { distinctBuilds(excluding: nil) }

    func isSameBuild(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Bool {
        (variant(of: a) ?? "").lowercased() == (variant(of: b) ?? "").lowercased()
    }

    func buildTitle(_ build: CatalogueBuild) -> String { variant(of: build) ?? "\(name) \(build.version)" }
}

extension CatalogueBuild {
    /// "5 days ago · TubeVault"
    var ageAndSource: String {
        let source = sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return [Fmt.age(date), source.isEmpty ? nil : source].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Small pieces

/// A tweak's symbol on a soft tile tinted with the app's colour.
struct TweakGlyph: View {
    let symbol: String
    var size: CGFloat = 36
    var tint: Color

    var body: some View {
        Image(systemName: UIImage(systemName: symbol) == nil ? "puzzlepiece.extension" : symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.opacity(0.55), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// Up to five tweak symbols in a row: a build's character at a glance.
struct TweakStrip: View {
    let tweaks: BuildTweaks
    var tint: Color
    var size: CGFloat = 24
    var limit = 5

    var body: some View {
        HStack(spacing: 5) {
            ForEach(tweaks.shown.prefix(limit)) { TweakGlyph(symbol: $0.symbol, size: size, tint: tint) }
        }
        .accessibilityLabel(tweaks.shown.prefix(limit).map(\.name).joined(separator: ", "))
    }
}

/// One tweak as a list row: symbol, name, what it does.
struct TweakRow: View {
    let tweak: TweakInfo
    var tint: Color
    var open: (TweakInfo) -> Void

    var body: some View {
        Button { open(tweak) } label: {
            HStack(spacing: 14) {
                TweakGlyph(symbol: tweak.symbol, size: 38, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tweak.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    if !tweak.summary.isEmpty {
                        Text(tweak.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A build's tweaks as rows in a card: the first few, then Show all.
struct TweakRowsCard: View {
    let tweaks: BuildTweaks
    var tint: Color
    var limit = 5
    var card = true
    var open: (TweakInfo) -> Void
    @State private var all = false

    var body: some View {
        let shown = all ? tweaks.shown : Array(tweaks.shown.prefix(limit))
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, tweak in
                    TweakRow(tweak: tweak, tint: tint, open: open)
                        .overlay(alignment: .bottom) {
                            if i < shown.count - 1 || tweaks.shown.count > shown.count { RowSeparator(leadingInset: 68) }
                        }
                }
                if tweaks.shown.count > shown.count {
                    Button { withAnimation(Theme.smooth) { all = true } } label: {
                        HStack {
                            Text("Show all \(tweaks.shown.count)").foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(card ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            if tweaks.fixes > 0 {
                Text(tweaks.fixes == 1 ? "Plus 1 sideloading fix." : "Plus \(tweaks.fixes) sideloading fixes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, card ? 0 : 10)
            }
        }
    }
}

// MARK: - 1. Shelf: build cards under the hero

struct BuildShelf: View {
    let group: AppGroup
    let current: CatalogueBuild
    var tint: Color
    var select: (CatalogueBuild) -> Void

    var body: some View {
        let builds = group.allDistinctBuilds()
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(builds) { build in
                        let on = group.isSameBuild(build, current)
                        Button { select(build) } label: { card(build, on: on) }
                            .buttonStyle(.plain)
                            .id(build.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, Theme.margin)
            }
            .scrollIndicators(.never)
            .scrollTargetBehavior(.viewAligned)
            .onAppear {
                if let on = builds.first(where: { group.isSameBuild($0, current) }) { proxy.scrollTo(on.id, anchor: .center) }
            }
        }
    }

    private func card(_ build: CatalogueBuild, on: Bool) -> some View {
        let tweaks = BuildTweaks(build)
        return VStack(alignment: .leading, spacing: 0) {
            Text(group.buildTitle(build))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(Fmt.age(build.date) ?? " ")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Spacer(minLength: 10)
            if tweaks.isEmpty {
                Text("No tweaks").font(.footnote).foregroundStyle(.tertiary).frame(height: 22, alignment: .bottom)
            } else {
                TweakStrip(tweaks: tweaks, tint: tint, size: 22, limit: 4)
            }
        }
        .padding(12)
        .frame(width: 148, height: 112, alignment: .topLeading)
        .background(on ? Theme.raised : Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(on ? 0.9 : 0), lineWidth: 1.5)
        }
    }
}

// MARK: - 2. Menu: the build name opens a picker; tweaks as tiles

struct TweakTiles: View {
    let tweaks: BuildTweaks
    var tint: Color
    var limit = 6
    var open: (TweakInfo) -> Void
    @State private var all = false

    var body: some View {
        let shown = all ? tweaks.shown : Array(tweaks.shown.prefix(limit))
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(shown) { tweak in
                    Button { open(tweak) } label: { tile(tweak) }.buttonStyle(.plain)
                }
            }
            if tweaks.shown.count > shown.count {
                Button("Show all \(tweaks.shown.count)") { withAnimation(Theme.smooth) { all = true } }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            if tweaks.fixes > 0 {
                Text(tweaks.fixes == 1 ? "Plus 1 sideloading fix." : "Plus \(tweaks.fixes) sideloading fixes.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }

    private func tile(_ tweak: TweakInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TweakGlyph(symbol: tweak.symbol, size: 34, tint: tint)
            Spacer(minLength: 10)
            Text(tweak.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Text(tweak.summary.isEmpty ? " " : tweak.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct BuildPickerSheet: View {
    let group: AppGroup
    let current: CatalogueBuild
    var tint: Color
    var select: (CatalogueBuild) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    let builds = group.allDistinctBuilds()
                    ForEach(Array(builds.enumerated()), id: \.element.id) { i, build in
                        Button { select(build); dismiss() } label: {
                            BuildListRow(group: group, build: build, on: group.isSameBuild(build, current), tint: tint)
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { if i < builds.count - 1 { RowSeparator(leadingInset: 16) } }
                    }
                }
                .cardBackground()
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 30)
            }
            .navigationTitle("Builds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.sheet)
    }
}

/// A build as a list row: name, age and source, its tweak symbols; a tick on the current one.
struct BuildListRow: View {
    let group: AppGroup
    let build: CatalogueBuild
    var on: Bool
    var tint: Color

    var body: some View {
        let tweaks = BuildTweaks(build)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.buildTitle(build)).font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text(build.ageAndSource).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                if !tweaks.isEmpty { TweakStrip(tweaks: tweaks, tint: tint, size: 22, limit: 6) }
            }
            Spacer(minLength: 8)
            Image(systemName: on ? "checkmark" : "chevron.forward")
                .font(.system(size: on ? 16 : 13, weight: .semibold))
                .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

// MARK: - 4. Find: every tweak across the app's builds; pick one to see which builds have it

struct TweakFinder: View {
    let group: AppGroup
    let current: CatalogueBuild
    var tint: Color
    @Binding var find: String?
    var select: (CatalogueBuild) -> Void
    var open: (TweakInfo) -> Void

    var body: some View {
        let builds = group.allDistinctBuilds()
        let perBuild = builds.map { ($0, BuildTweaks($0)) }
        let currentIDs = Set(BuildTweaks(current).shown.map(\.id))
        let all = Self.union(perBuild.map(\.1))
        let picked = all.first { $0.id == find }
        let matching = perBuild.filter { pair in picked.map { p in pair.1.shown.contains { $0.id == p.id } } ?? true }

        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(all) { tweak in
                        Button {
                            withAnimation(Theme.smooth) { find = find == tweak.id ? nil : tweak.id }
                        } label: {
                            tile(tweak, inCurrent: currentIDs.contains(tweak.id), on: find == tweak.id)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.margin)
            }
            .scrollIndicators(.never)

            if let picked {
                Button { open(picked) } label: {
                    HStack(spacing: 6) {
                        Text(picked.summary.isEmpty ? picked.name : picked.summary)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Theme.margin + 4)
            }

            SectionHeader(title: picked.map { "Builds with \($0.name)" } ?? "Builds")
                .padding(.top, 14)
            VStack(spacing: 0) {
                ForEach(Array(matching.enumerated()), id: \.element.0.id) { i, pair in
                    Button { select(pair.0) } label: {
                        BuildListRow(group: group, build: pair.0, on: group.isSameBuild(pair.0, current), tint: tint)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { if i < matching.count - 1 { RowSeparator(leadingInset: 16) } }
                }
            }
            .cardBackground()
            .padding(.horizontal, Theme.margin)
        }
    }

    /// Tweaks across builds, the ones most builds carry first.
    static func union(_ all: [BuildTweaks]) -> [TweakInfo] {
        var count: [String: Int] = [:]
        var info: [String: TweakInfo] = [:]
        for tweaks in all { for t in tweaks.shown { count[t.id, default: 0] += 1; info[t.id] = t } }
        return info.values.sorted { a, b in
            let ca = count[a.id] ?? 0, cb = count[b.id] ?? 0
            return ca != cb ? ca > cb : a.rank < b.rank
        }
    }

    private func tile(_ tweak: TweakInfo, inCurrent: Bool, on: Bool) -> some View {
        VStack(spacing: 8) {
            TweakGlyph(symbol: tweak.symbol, size: 40, tint: tint)
            Text(tweak.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
        }
        .padding(.top, 12)
        .padding(.horizontal, 6)
        .frame(width: 92, height: 100)
        .background(on ? Theme.raised : Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(on ? 0.9 : 0), lineWidth: 1.5)
        }
        .opacity(inCurrent || on ? 1 : 0.5)
    }
}

// MARK: - 5. Grid: builds side by side against the tweaks that matter

struct BuildCompareGrid: View {
    let group: AppGroup
    let current: CatalogueBuild
    var tint: Color
    var rows = 7
    var select: (CatalogueBuild) -> Void
    var open: (TweakInfo) -> Void

    private let header: CGFloat = 74
    private let row: CGFloat = 46
    private let column: CGFloat = 96
    private let lead: CGFloat = 150

    var body: some View {
        let builds = group.allDistinctBuilds()
        let perBuild = builds.map { ($0, Set(BuildTweaks($0).shown.map(\.id))) }
        let tweaks = Array(TweakFinder.union(builds.map { BuildTweaks($0) }).prefix(rows))

        HStack(alignment: .top, spacing: 0) {
            // Tweak names, pinned.
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: header)
                ForEach(tweaks) { tweak in
                    Button { open(tweak) } label: {
                        HStack(spacing: 10) {
                            TweakGlyph(symbol: tweak.symbol, size: 28, tint: tint)
                            Text(tweak.name).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                        }
                        .frame(height: row, alignment: .leading)
                        .padding(.leading, 14)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .top) { RowSeparator() }
                }
            }
            .frame(width: lead, alignment: .leading)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(perBuild, id: \.0.id) { build, has in
                            let on = group.isSameBuild(build, current)
                            Button { select(build) } label: {
                                VStack(spacing: 0) {
                                    VStack(spacing: 3) {
                                        Text(group.buildTitle(build))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                        Text(Fmt.age(build.date) ?? "")
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(height: header)
                                    ForEach(tweaks) { tweak in
                                        Group {
                                            if has.contains(tweak.id) {
                                                Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                                                    .foregroundStyle(.primary)
                                            } else {
                                                Circle().fill(.quaternary).frame(width: 5, height: 5)
                                            }
                                        }
                                        .frame(width: column, height: row)
                                        .overlay(alignment: .top) { RowSeparator() }
                                    }
                                }
                                .frame(width: column)
                                .padding(.bottom, 8)
                                .background(on ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(build.id)
                        }
                    }
                    .padding(.trailing, 8)
                }
                .scrollIndicators(.never)
                .onAppear {
                    if let on = builds.first(where: { group.isSameBuild($0, current) }) { proxy.scrollTo(on.id, anchor: .leading) }
                }
            }
        }
        .padding(.vertical, 6)
        .cardBackground()
        .padding(.horizontal, Theme.margin)
    }
}

// MARK: - Tweak detail (every variant)

extension TweakInfo {
    /// A tweak with no summary, features or link has nothing for the detail sheet to show.
    var hasDetail: Bool { !summary.isEmpty || !features.isEmpty || !link.isEmpty }
}

/// DEBUG `-FSTweakSheet 0|1|2|3`: 0 today's sheet, 1 fitted sheet, 2 tinted page, 3 inline in the fold.
enum TweakDetailStyle: Int {
    case current = 0, fitted, tinted, inline

    static var chosen: TweakDetailStyle {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSTweakSheet"),
           let value = Int(raw), let style = TweakDetailStyle(rawValue: value) { return style }
        #endif
        return .current
    }
}

struct TweakDetailSheet: View {
    let tweak: TweakInfo
    var tint: Color

    var body: some View {
        switch TweakDetailStyle.chosen {
        case .fitted: FittedTweakDetail(tweak: tweak, tint: tint)
        case .tinted: TintedTweakDetail(tweak: tweak, tint: tint)
        case .current, .inline: CurrentTweakDetail(tweak: tweak, tint: tint)
        }
    }
}

/// Variant 0: the sheet as it was.
private struct CurrentTweakDetail: View {
    let tweak: TweakInfo
    var tint: Color

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    TweakGlyph(symbol: tweak.symbol, size: 56, tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tweak.name).font(.title2.bold())
                        if !tweak.author.isEmpty {
                            Text("by \(tweak.author)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if !tweak.summary.isEmpty {
                    Text(tweak.summary).font(.body).padding(.top, 18)
                }
                if !tweak.features.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(tweak.features, id: \.self) { feature in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
                                Text(feature).font(.body)
                            }
                        }
                    }
                    .padding(.top, 18)
                }
                if let url = URL(string: tweak.link), !tweak.link.isEmpty {
                    Link(destination: url) {
                        HStack {
                            Text("Project page").foregroundStyle(.primary)
                            Spacer()
                            Text(url.host() ?? "").foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.forward").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .cardBackground()
                    }
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)
            .padding(.bottom, 30)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.sheet)
    }
}

/// Variant 1: a sheet whose height fits its content, scrolling only once the content passes most of the screen.
private struct FittedTweakDetail: View {
    let tweak: TweakInfo
    var tint: Color
    @State private var contentHeight: CGFloat = 0

    private let margin: CGFloat = 24
    private let top: CGFloat = 30
    private let bottom: CGFloat = 30
    private let gap: CGFloat = 18
    private let rowHeight: CGFloat = 52
    private let maxHeightFraction: CGFloat = 0.85
    private let unmeasuredHeight: CGFloat = 360

    var body: some View {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.first ?? 900
        let tall = contentHeight > screen * maxHeightFraction
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    TweakGlyph(symbol: tweak.symbol, size: 52, tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tweak.name).font(.title3.bold())
                        if !tweak.author.isEmpty {
                            Text("by \(tweak.author)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if !tweak.summary.isEmpty {
                    Text(tweak.summary).font(.body).padding(.top, gap)
                }
                if !tweak.features.isEmpty {
                    FeatureRowsCard(features: tweak.features, tint: tint)
                        .padding(.top, gap)
                }
                if let url = URL(string: tweak.link), !tweak.link.isEmpty {
                    Link(destination: url) {
                        HStack(spacing: 8) {
                            Text("Project page").foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(url.host() ?? "").foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: rowHeight)
                        .cardBackground()
                    }
                    .padding(.top, gap)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .presentationDetents([tall ? .large : .height(contentHeight > 0 ? contentHeight : unmeasuredHeight)])
        .presentationBackground(Theme.sheet)
    }
}

/// Variant 2: a full-height tinted page, the header glowing in the app's colour and the rest on the sheet.
private struct TintedTweakDetail: View {
    let tweak: TweakInfo
    var tint: Color
    @Environment(\.tintedCard) private var card

    private let margin: CGFloat = 24
    private let gap: CGFloat = 20
    private let sectionGap: CGFloat = 10
    private let rowHeight: CGFloat = 48

    var body: some View {
        let linkURL: URL? = tweak.link.isEmpty ? nil : URL(string: tweak.link)
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    TweakGlyph(symbol: tweak.symbol, size: 72, tint: tint)
                    Text(tweak.name).font(.title2.bold()).multilineTextAlignment(.center)
                    if !tweak.author.isEmpty {
                        Text("by \(tweak.author)").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, margin)
                .padding(.top, 24)
                .padding(.bottom, 4)

                VStack(alignment: .leading, spacing: gap) {
                    if !tweak.summary.isEmpty {
                        Text(tweak.summary).font(.body)
                    }
                    if !tweak.features.isEmpty {
                        VStack(alignment: .leading, spacing: sectionGap) {
                            sectionLabel("Features")
                            FeatureRowsCard(features: tweak.features, tint: tint)
                        }
                    }
                    if !tweak.author.isEmpty || linkURL != nil {
                        VStack(alignment: .leading, spacing: sectionGap) {
                            sectionLabel("Made by")
                            VStack(spacing: 0) {
                                if !tweak.author.isEmpty {
                                    HStack {
                                        Text("by \(tweak.author)").foregroundStyle(.primary)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: rowHeight)
                                    if linkURL != nil {
                                        Rectangle()
                                            .fill(Color.primary.opacity(0.1))
                                            .frame(height: 0.5)
                                            .padding(.leading, 16)
                                    }
                                }
                                if let linkURL {
                                    Link(destination: linkURL) {
                                        HStack(spacing: 8) {
                                            Text("Project page").foregroundStyle(.primary)
                                            Spacer(minLength: 8)
                                            Text(linkURL.host() ?? "").foregroundStyle(.secondary).lineLimit(1)
                                            Image(systemName: "arrow.up.forward")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: rowHeight)
                                        .contentShape(Rectangle())
                                    }
                                }
                            }
                            .cardBackground()
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.top, gap)
                .padding(.bottom, 30)
            }
        }
        .background(alignment: .top) {
            wash
                .frame(height: 360)
                .ignoresSafeArea(edges: .top)
        }
        .background(Theme.sheet)
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
    }

    @ViewBuilder private var wash: some View {
        if card.isLight {
            LinearGradient(stops: [
                .init(color: card.pastel(tint, saturation: TintedCardStyle.washSaturation), location: 0),
                .init(color: Theme.sheet, location: TintedCardStyle.washExtent)
            ], startPoint: .top, endPoint: .bottom)
        } else {
            ZStack {
                LinearGradient(stops: [
                    .init(color: card.base, location: 0),
                    .init(color: card.base.opacity(0.6), location: 0.55),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [tint.opacity(card.wash(0.42)), tint.opacity(card.wash(0.12)), .clear],
                               center: .top, startRadius: 0, endRadius: 280)
            }
        }
    }
}

/// Features in a card: a small tinted tick per row, with hairlines inset to the text.
private struct FeatureRowsCard: View {
    let features: [String]
    var tint: Color
    @Environment(\.tintedCard) private var card

    private let inset: CGFloat = 16
    private let vertical: CGFloat = 13
    private let checkWidth: CGFloat = 14
    private let checkGap: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                HStack(alignment: .firstTextBaseline, spacing: checkGap) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(card.ink(tint))
                        .frame(width: checkWidth, alignment: .leading)
                    Text(feature).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, inset)
                .padding(.vertical, vertical)
                if index < features.count - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 0.5)
                        .padding(.leading, inset + checkWidth + checkGap)
                }
            }
        }
        .cardBackground()
    }
}
