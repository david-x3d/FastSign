import SwiftUI

struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Namespace private var zoom
    /// The category the thumb index shows. Remembered on this phone only (a convenience, not state that matters).
    @AppStorage("browse.category") private var category = "social"

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.browsePath) {
            ScrollView {
                PageHeader(title: "Discover")
                content
                    .animation(Theme.smooth, value: model.catalogue.home == nil)
            }
            .background(Theme.canvas)
            .navigationTitle("Discover")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { route in
                AppPageView(route: route)
                    .modifier(ZoomDestination(id: route.groupKey, namespace: zoom, enabled: route.fromCard))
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
                case .sources: SourcesView()
                }
            }
            .navigationDestination(for: SourceRoute.self) { SourceAppsView(sourceID: $0.id) }
            .onChange(of: model.pendingAppBundleID) { _, id in
                guard let id else { return }
                model.pendingAppBundleID = nil
                model.browsePath.append(AppRoute(groupKey: id.lowercased()))
            }
            #if DEBUG
            .task { await lens() }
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
                if !catalogue.picks.isEmpty {
                    picks
                        .padding(.bottom, Theme.groupGap)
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
                FromYourSources(margin: layout.margin)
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
            NavigationLink(value: ListRoute.trending) { SectionHeader(title: "Top this week", chevron: true) }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            VStack(spacing: 0) {
                ForEach(Array(top.enumerated()), id: \.element.id) { i, item in
                    if let build = item.build {
                        topRow(item, build: build, last: i == top.count - 1)
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, Theme.groupGap)
        }
    }

    /// The ten newest builds.
    @ViewBuilder private func latest(margin: CGFloat) -> some View {
        let latest = model.catalogue.latest
        if !latest.isEmpty {
            NavigationLink(value: ListRoute.latest) { SectionHeader(title: "Latest", chevron: true) }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            ForEach(Array(latest.prefix(10).enumerated()), id: \.element.id) { i, build in
                latestRow(build, last: i == min(latest.count, 10) - 1)
            }
            .padding(.horizontal, margin)
        }
    }

    // MARK: Best Picks

    /// Compact 112 pt banners, paged, the next one peeking 40 pt so the row reads as swipeable.
    private var picks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Theme.margin) {
                ForEach(model.catalogue.picks) { pick in
                    let build = model.catalogue.current(pick)
                    NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id, fromCard: true)) {
                        BestPickBanner(build: build)
                    }
                    .buttonStyle(PressScale())
                    .modifier(ZoomSource(id: build.groupKey, namespace: zoom))
                    // iPad, regular: two across, each (content - 16) / 2.
                    .containerRelativeFrame(.horizontal) { width, _ in
                        layout.regular ? max(0, (width - Theme.margin) / 2) : max(0, width - 40)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, layout.margin, for: .scrollContent)
        .modifier(OnePageAtATime())
    }

    // MARK: Top this week

    /// This week's real download count in Mono instead of a Get: Get stays on the cover rows and the Best Pick
    /// banner, and the number is the reason the app is on this list.
    private func topRow(_ item: TrendingItem, build: CatalogueBuild, last: Bool) -> some View {
        BuildRow(build: build, rank: item.rank, showsSeparator: !last) {
            Text(Fmt.count(item.trend.downloads))
                .font(.custom(Mono.regular, size: 15, relativeTo: .subheadline))
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(item.trend.downloads) downloads this week")
        }
    }

    /// Latest: the build's own name and version, and a quiet chevron: the row opens the app page, where Get is.
    private func latestRow(_ upload: CatalogueBuild, last: Bool) -> some View {
        BuildRow(build: model.catalogue.current(upload), showsSeparator: !last) { RowChevron() }
    }

    #if DEBUG
    /// DEBUG lens: `-FSLens browse-<slug>` shows that category on Discover; `browse-page-<slug>` opens its page;
    /// `browse-end-<slug>` opens the page scrolled to Up next.
    private func lens() async {
        guard let lens = UserDefaults.standard.string(forKey: "FSLens"), lens.hasPrefix("browse-") else { return }
        model.showOnboarding = false
        var rest = String(lens.dropFirst("browse-".count))
        var push = false
        if rest.hasPrefix("page-") { rest = String(rest.dropFirst(5)); push = true }
        if rest.hasPrefix("end-") { rest = String(rest.dropFirst(4)); push = true; DiscoverLens.scrollToEnd = true }
        category = rest
        guard push else { return }
        for _ in 0..<300 where !model.catalogue.fullyLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        model.browsePath.append(CategoryRoute(slug: rest))
    }
    #endif
}

#if DEBUG
enum DiscoverLens { @MainActor static var scrollToEnd = false }
#endif

/// Best Pick as a compact banner: icon, name, build, Get, lit by the icon's colour from the left.
struct BestPickBanner: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild

    var body: some View {
        let name = model.catalogue.displayName(for: build.bundleID, fallback: build.rawName)
        let variant = model.catalogue.variant(of: build)
        let icon = model.catalogue.iconURL(for: build)
        PaletteReader(url: icon) { palette in
            HStack(spacing: Theme.margin) {
                AppIcon(url: icon, size: 80)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    if let variant {
                        Text(variant).font(.subheadline).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                CardGetButton(build: build)
            }
            .padding(Theme.margin)
            .frame(height: 112)
            .background {
                ZStack {
                    Theme.pickCard
                    SoftGlow(palette: palette, center: UnitPoint(x: 0.12, y: 0.5), radius: 260)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
        .accessibilityElement(children: .contain)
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
                                .accessibilityLabel("\(item.trend.downloads) downloads")
                        }
                    }
                }
            }
            .padding(.horizontal, layout.margin)
        }
        .background(Theme.canvas)
        .navigationTitle("Trending")
        .navigationBarTitleDisplayMode(.large)
    }
}

struct LatestListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let items = model.catalogue.latest
                ForEach(Array(items.enumerated()), id: \.element.id) { i, upload in
                    let build = model.catalogue.current(upload)
                    BuildRow(build: build, showsSeparator: i < items.count - 1) {
                        RowGetButton(build: build)
                    }
                }
            }
            .padding(.horizontal, layout.margin)
        }
        .background(Theme.canvas)
        .navigationTitle("Latest")
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Motion helpers

/// Pages snap one at a time on 18+ (a hard flick can't skip past a page).
struct OnePageAtATime: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        } else {
            content.scrollTargetBehavior(.viewAligned)
        }
    }
}

/// Card zooms into its app page (iOS 18+).
struct ZoomSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

struct ZoomDestination: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    var enabled = true
    func body(content: Content) -> some View {
        if #available(iOS 18, *), enabled {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}
