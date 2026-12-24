import SwiftUI

struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @ViewState private var didOpenLens = false
    @Namespace private var zoom
    #endif
    /// The category the thumb index shows. Remembered on this phone only (a convenience, not state that matters).
    @AppStorage("browse.category") private var category = "social"
    /// Which half the title shows, remembered the same way, so someone who lives in their sources lands on them.
    @AppStorage(DiscoverSide.storageKey) private var side = DiscoverSide.fastSign
    @ViewState private var pull = PullState()

    /// Without the store there is only the sources' half, under its own name.
    static let title = OfficialFeed.isIncluded ? "Discover" : "Sources"
    private var showsSources: Bool { side == .sources || !OfficialFeed.isIncluded }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.browsePath) {
            ScrollViewReader { proxy in
                ScrollView {
                    PageHeader(title: Self.title, side: OfficialFeed.isIncluded ? $side : nil)
                        .id("top")
                    // Both halves in one ZStack so the slide overlaps them instead of stacking them for a moment.
                    ZStack(alignment: .top) {
                        if showsSources {
                            SourcesHome()
                                .transition(slide(from: 1))
                        } else {
                            VStack(alignment: .leading, spacing: 0) { content }
                                .animation(Theme.smooth, value: model.catalogue.home == nil)
                                .transition(slide(from: -1))
                        }
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .pullToRefresh(pull) { await model.catalogue.pullToRefresh() }
                .onChange(of: side) { _, _ in proxy.scrollTo("top", anchor: .top) }
            }
            .sensoryFeedback(.selection, trigger: side)
            // People arrive from a chat with a link already copied: look each time FastSign comes forward.
            .task(id: scenePhase) {
                if scenePhase == .active { await SourceClipboard.shared.check() }
                if scenePhase == .background { SourceClipboard.shared.leave() }
            }
            .background(Theme.canvas)
            .navigationTitle(Self.title)
            // Inline even though the bar is hidden: a large title makes UIKit bounce a pull back to a spot 54pt short
            // of the top, then jump the rest of the way once the bounce ends.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { route in
                AppPageView(route: route)
                    #if DEBUG
                    .modifier(ZoomDestination(id: route.groupKey, namespace: zoom, enabled: route.fromCard))
                    #endif
            }
            .navigationDestination(for: CategoryRoute.self) { route in
                CategoryPageView(slug: route.slug) { next in
                    withAnimation(Theme.smooth) { category = next }
                    if !model.browsePath.isEmpty { model.browsePath.removeLast() }
                    model.browsePath.append(CategoryRoute(slug: next))
                }
            }
            .navigationDestination(for: ListRoute.self) { list in
                switch list {
                case .trending: TrendingListView()
                case .latest: LatestListView()
                }
            }
            .navigationDestination(for: SourceRoute.self) { SourceAppsView(sourceID: $0.id) }
            .onChange(of: model.pendingAppBundleID) { _, id in
                guard let id else { return }
                model.pendingAppBundleID = nil
                model.browsePath.append(AppRoute(groupKey: id.lowercased()))
            }
            #if DEBUG
            .task { LaunchTiming.mark("discover appeared"); await lens() }
            #endif
        }
    }

    @ViewBuilder private var content: some View {
        let catalogue = model.catalogue
        if !catalogue.hasBrowse {
            switch catalogue.phase {
            case .failed(let message):
                ContentUnavailableView {
                    Label("Offline", systemImage: "wifi.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await catalogue.load(force: true) } }
                        .glassAction()
                }
                .padding(.top, 80)
            default:
                DiscoverSkeleton()
            }
        } else {
            // A plain VStack: the page is short and fixed, and a LazyVStack re-measures the rows above as you scroll
            // back up, which makes the top snap into place.
            VStack(alignment: .leading, spacing: 0) {
                if SourceClipboard.shared.offersLink {
                    ClipboardCard()
                        .padding(.horizontal, layout.margin)
                        .padding(.bottom, Theme.margin)
                        .transition(.opacity)
                }
                if !catalogue.categories.isEmpty {
                    if layout.regular {
                        // iPad, regular: the sidebar holds the categories by name, so Discover shows their shelves
                        // without the thumb index.
                        CategoryShelves()
                            .padding(.bottom, Theme.groupGap)
                    } else {
                        ThumbIndex(selected: $category)
                            .padding(.bottom, Theme.groupGap)
                    }
                }
                // Under the categories, a section like Most downloaded: the picks are second to browsing, not a banner.
                if !catalogue.picks.isEmpty {
                    picks
                        .padding(.bottom, Theme.groupGap)
                }
                if layout.twoUp {
                    HStack(alignment: .top, spacing: PageLayout.panelGap) {
                        VStack(alignment: .leading, spacing: 0) { topThisWeek(margin: 0) }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 0) { latest(margin: 0) }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .padding(.horizontal, layout.margin)
                    .environment(\.pageLayout, PageLayout(margin: 0, width: layout.width, regular: true))
                } else {
                    topThisWeek(margin: layout.margin)
                    latest(margin: layout.margin)
                }
                if let notice = catalogue.feedNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
            }
            .padding(.bottom, 24)
            .transition(.opacity)
        }
    }

    /// The five most downloaded this week, each with its count. `margin` is the page's, or 0 inside an iPad column.
    @ViewBuilder private func topThisWeek(margin: CGFloat) -> some View {
        let top = model.catalogue.trending.filter { $0.build != nil }.prefix(5)
        if !top.isEmpty {
            NavigationLink(value: ListRoute.trending) { SectionHeader(title: "Most downloaded", chevron: true, detail: "This week") }
                .buttonStyle(.plain)
                .padding(.bottom, 16)
            VStack(spacing: 0) {
                ForEach(Array(top.enumerated()), id: \.element.id) { i, item in
                    if let build = item.build {
                        topRow(item, build: build, last: i == top.count - 1)
                    }
                }
            }
            .rowCard(margin: margin)
            .padding(.bottom, Theme.groupGap)
        }
    }

    /// The ten newest builds.
    @ViewBuilder private func latest(margin: CGFloat) -> some View {
        let latest = model.catalogue.latest
        if !latest.isEmpty {
            NavigationLink(value: ListRoute.latest) { SectionHeader(title: "Latest", chevron: true) }
                .buttonStyle(.plain)
                .padding(.bottom, 16)
            VStack(spacing: 0) {
                ForEach(Array(latest.prefix(10).enumerated()), id: \.element.id) { i, build in
                    latestRow(build, last: i == min(latest.count, 10) - 1)
                }
            }
            .rowCard(margin: margin)
        }
    }

    /// The outgoing half drifts a third of the width towards its own word and fades; the incoming one comes
    /// from the same side, so the content moves the way the words read.
    private func slide(from direction: CGFloat) -> AnyTransition {
        let width = layout.width > 0 ? layout.width : 400
        return .offset(x: direction * width / 3).combined(with: .opacity)
    }

    // MARK: Most wanted

    /// The hand-picked apps as equal tiles under their own heading, two to a row; an odd last one takes the width.
    /// The grey line says why they're here: the most wanted apps, each on a build FastSign picked.
    private var picks: some View {
        let builds = model.catalogue.picks.map { model.catalogue.current($0) }
        let rows = stride(from: 0, to: builds.count, by: 2).map { Array(builds[$0..<min($0 + 2, builds.count)]) }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Most wanted", detail: "Hand-picked builds")
                .padding(.bottom, 16)
            VStack(spacing: PickTile.gap) {
                ForEach(rows, id: \.first?.id) { row in
                    HStack(spacing: PickTile.gap) {
                        ForEach(row) { build in
                            NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id, fromCard: true)) {
                                PickTile(build: build)
                            }
                            .buttonStyle(PressScale())
                            #if DEBUG
                            .modifier(ZoomSource(id: build.groupKey, namespace: zoom))
                            #endif
                        }
                    }
                }
            }
            .padding(.horizontal, layout.margin)
        }
    }

    // MARK: Most downloaded this week

    /// This week's real download count in Mono instead of a Get: Get stays on the cover rows, and the number is
    /// the reason the app is on this list.
    private func topRow(_ item: TrendingItem, build: CatalogueBuild, last: Bool) -> some View {
        BuildRow(build: build, rank: item.rank, showsSeparator: !last) {
            Text(Fmt.count(item.trend.downloads))
                .font(.custom(Mono.regular, size: 15, relativeTo: .subheadline))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
                .accessibilityLabel("\(item.trend.downloads) downloads this week")
        }
    }

    /// Latest: the build's own name and version, and a quiet chevron: the row opens the app page, where Get is.
    private func latestRow(_ upload: CatalogueBuild, last: Bool) -> some View {
        BuildRow(build: model.catalogue.current(upload), showsSeparator: !last) { RowChevron() }
    }

    #if DEBUG
    /// DEBUG lens: `-FSLens browse-<slug>` shows that category on Discover; `browse-page-<slug>` opens its page;
    /// `browse-end-<slug>` opens the page scrolled to Up next. `app-page -FSLensApp <bundle ID>` opens that app's page
    /// (`-FSLensBuild <feed id>` on that build).
    private func lens() async {
        // Discover appears again during an interactive pop. A launch route is consumed once.
        guard !didOpenLens, let lens = UserDefaults.standard.string(forKey: "FSLens") else { return }
        if lens == "app-page", let id = UserDefaults.standard.string(forKey: "FSLensApp") {
            model.showOnboarding = false
            for _ in 0..<300 where !model.catalogue.groupsComplete { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, !didOpenLens, model.browsePath.isEmpty else { return }
            if let group = model.catalogue.group(for: id) {
                didOpenLens = true
                let build = UserDefaults.standard.string(forKey: "FSLensBuild") ?? group.rowBuild.id
                model.browsePath.append(AppRoute(groupKey: group.id, buildID: build))
            }
            return
        }
        guard lens.hasPrefix("browse-") else { return }
        model.showOnboarding = false
        var rest = String(lens.dropFirst("browse-".count))
        var push = false
        if rest.hasPrefix("page-") { rest = String(rest.dropFirst(5)); push = true }
        if rest.hasPrefix("end-") { rest = String(rest.dropFirst(4)); push = true; DiscoverLens.scrollToEnd = true }
        category = rest
        guard push else { return }
        for _ in 0..<300 where !model.catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled, !didOpenLens, model.browsePath.isEmpty else { return }
        didOpenLens = true
        model.browsePath.append(CategoryRoute(slug: rest))
    }
    #endif
}

#if DEBUG
enum DiscoverLens { @MainActor static var scrollToEnd = false }
#endif

/// The two halves of Discover: FastSign's catalogue and the user's own sources.
enum DiscoverSide: String, Codable, CaseIterable, Sendable {
    case fastSign, sources
    static let storageKey = "discover.side"
    var title: String { self == .fastSign ? "FastSign" : "Sources" }
}

extension View {
    /// Rows in Library's quiet card, inset by the page margin (0 inside an iPad column).
    func quietCard(margin: CGFloat) -> some View {
        padding(.horizontal, Theme.margin)
            .cardBackground(Theme.quietCard)
            .padding(.horizontal, margin)
    }

    /// A list of 64 pt rows in the quiet card. Rows leave 8 pt above and below their 48 pt icons; 8 more each end
    /// puts the first and last icons 16 pt from the card's edge, the same as from its side.
    func rowCard(margin: CGFloat) -> some View {
        padding(.vertical, 8).quietCard(margin: margin)
    }
}

/// A Most wanted pick: icon, name and build on a tinted tile lit faintly by the icon's colour from the left.
/// It opens the app page (Get is there). No chevron: at half width the build's name needs the room, and a lit
/// tile already reads as something to tap.
struct PickTile: View {
    static let gap: CGFloat = 12

    /// The build's name and version only, for half a row: "Taurus 0.60.5 (Spotify 9.0)" -> "Taurus 0.60.5".
    static func short(_ variant: String) -> String {
        var words: [Substring] = []
        for word in variant.split(separator: " ") {
            if word.hasPrefix("(") || word.hasPrefix("[") || word == "-" { break }
            words.append(word)
            if word.first?.isNumber == true { break }
        }
        return words.isEmpty ? variant : words.joined(separator: " ")
    }
    @Environment(AppModel.self) private var model
    @Environment(\.tintedCard) private var card
    let build: CatalogueBuild

    var body: some View {
        let name = model.catalogue.displayName(for: build.groupKey, fallback: build.rawName)
        let variant = model.catalogue.variant(of: build)
        let icon = model.catalogue.iconURL(for: build)
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        PaletteReader(url: icon) { palette in
            HStack(spacing: 12) {
                AppIcon(url: icon, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    if let variant {
                        Text(Self.short(variant)).font(.subheadline).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, Theme.margin)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background {
                if card.isLight {
                    let hue = (palette ?? .neutral).dominant.color
                    ZStack {
                        Theme.card
                        LinearGradient(stops: [
                            .init(color: card.pastel(hue, saturation: TintedCardStyle.washSaturation), location: 0),
                            .init(color: Theme.card, location: TintedCardStyle.washExtent),
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                } else {
                    darkTile(palette)
                }
            }
            .clipShape(shape)
            .tintedCardEdge(shape)
        }
        .accessibilityElement(children: .combine)
    }

    private func darkTile(_ palette: IconPalette?) -> some View {
        ZStack {
            card.base
            SoftGlow(palette: palette, center: UnitPoint(x: 0, y: 0.5), radius: 170)
                .opacity(card.wash(0.45))
        }
    }
}

// MARK: - Full lists

struct TrendingListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let items = model.catalogue.trending
                ForEach(items) { item in
                    if let build = item.build {
                        BuildRow(build: build, rank: item.rank, showsSeparator: item.rank < items.count) {
                            Text(Fmt.count(item.trend.downloads))
                                .font(Mono.font(.subheadline))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 4)
                                .accessibilityLabel("\(item.trend.downloads) downloads")
                        }
                    }
                }
            }
            .padding(.horizontal, layout.margin)
        }
        .background(Theme.canvas)
        .navigationTitle("Most downloaded")
        .navigationBarTitleDisplayMode(.large)
    }
}

struct LatestListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @ViewState private var timeline: LatestTimeline?
    @ViewState private var visibleBuilds = LatestTimeline.initialCount
    /// The last row seen, moved as the list scrolls, drives the bounded icon prefetch just ahead.
    @ViewState private var prefetchAnchor = 0

    var body: some View {
        Group {
            if let timeline, !timeline.isEmpty {
                list(timeline)
            } else if case .failed(let message) = model.catalogue.phase {
                offline(message)
            } else if timeline != nil || model.catalogue.phase == .ready {
                nothingYet
            } else {
                loading
            }
        }
        .background(Theme.canvas)
        .navigationTitle("Latest")
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.catalogue.latestTimelineStage) { await syncSnapshot() }
    }

    private func list(_ timeline: LatestTimeline) -> some View {
        let limit = timeline.itemCount(forBuilds: visibleBuilds)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(timeline.items.prefix(limit)) { item in
                    itemView(item, in: timeline)
                }
                footer(timeline)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 36)
            }
        }
        .task(id: "\(prefetchAnchor / 4)-\(timeline.total)-\(timeline.isPartial)") {
            await prefetchNear(timeline)
        }
    }

    @ViewBuilder private func itemView(_ item: LatestTimeline.Item, in timeline: LatestTimeline) -> some View {
        switch item.kind {
        case .day(let day):
            Text(day.title)
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, layout.margin)
                .padding(.top, item.position == 0 ? 8 : 26)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
        case .build(let index, let lastInDay):
            let build = timeline.entries[index]
            BuildRow(build: build, showsSeparator: !lastInDay) {
                RowGetButton(build: build)
            }
            .padding(.horizontal, layout.margin)
            .onAppear { rowAppeared(buildIndex: index, in: timeline) }
        }
    }

    @ViewBuilder private func footer(_ timeline: LatestTimeline) -> some View {
        if visibleBuilds < timeline.total {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 1)
                .onAppear { loadMore(timeline) }
        } else if timeline.isPartial {
            Text("Showing the newest builds. Connect to load the rest.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            Text("That's every build.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private var loading: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { _ in SkeletonRow() }
            }
            .padding(.horizontal, layout.margin)
        }
        .accessibilityLabel("Loading")
    }

    private var nothingYet: some View {
        ContentUnavailableView("Nothing here yet", systemImage: "square.stack.3d.up")
    }

    private func offline(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Offline", systemImage: "wifi.slash")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await model.catalogue.load(force: true) } }
                .glassAction()
        }
        .padding(.top, 80)
    }

    /// Builds the immutable snapshot off the main actor. The complete catalogue upgrades a partial index
    /// snapshot once; after that a refresh leaves the open page exactly as it was.
    private func syncSnapshot() async {
        let stage = model.catalogue.latestTimelineStage
        guard stage > 0 else { return }
        if let timeline {
            let upgrade = timeline.isPartial && (stage == 2 || timeline.isEmpty)
            guard upgrade else { return }
        }
        let snapshot = await model.catalogue.makeLatestTimeline()
        guard !Task.isCancelled else { return }
        timeline = snapshot
        if snapshot.total == 0 {
            visibleBuilds = 0
        } else {
            let floor = LatestTimeline.initialVisibleCount(total: snapshot.total)
            visibleBuilds = min(max(visibleBuilds, floor), snapshot.total)
        }
    }

    private func rowAppeared(buildIndex: Int, in timeline: LatestTimeline) {
        if timeline.shouldPrefetch(buildIndex: buildIndex, visibleBuilds: visibleBuilds) {
            loadMore(timeline)
        }
        if buildIndex > prefetchAnchor { prefetchAnchor = buildIndex }
    }

    private func loadMore(_ timeline: LatestTimeline) {
        let next = LatestTimeline.nextVisibleCount(after: visibleBuilds, total: timeline.total)
        if next != visibleBuilds { visibleBuilds = next }
    }

    private func prefetchNear(_ timeline: LatestTimeline) async {
        let urls = timeline.prefetchIconURLs(after: prefetchAnchor) { build in
            model.catalogue.iconURL(for: build)
        }
        await LatestIconPrefetch.run(urls)
    }
}

#if DEBUG
// Compare the standard push with an interactive zoom while the two screens swap bars.
private let cardZoomEnabled = UserDefaults.standard.bool(forKey: "FSCardZoom")

private struct ZoomSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    func body(content: Content) -> some View {
        if #available(iOS 18, *), cardZoomEnabled {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct ZoomDestination: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let enabled: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18, *), cardZoomEnabled, enabled {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}
#endif
