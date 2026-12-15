import SwiftUI

struct BrowseView: View {
    @Environment(AppModel.self) private var model
    @State private var path = NavigationPath()
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                content
            }
            .background(Theme.canvas)
            .navigationTitle("Browse")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { AddMenu() } }
            .refreshable { await model.catalogue.load(force: true) }
            .navigationDestination(for: AppRoute.self) { route in
                AppPageView(route: route)
                    .modifier(ZoomDestination(id: route.groupKey, namespace: zoom, enabled: route.fromCard))
            }
            .navigationDestination(for: ListRoute.self) { list in
                switch list {
                case .trending: TrendingListView()
                case .latest: LatestListView()
                case .sources: SourcesView()
                }
            }
            .onChange(of: model.pendingAppBundleID) { _, id in
                guard let id else { return }
                model.pendingAppBundleID = nil
                path.append(AppRoute(groupKey: id.lowercased()))
            }
        }
    }

    @ViewBuilder private var content: some View {
        let c = model.catalogue
        if !c.hasBrowse {
            switch c.phase {
            case .failed(let message):
                EmptyState(title: "Browse is offline", message: message)
                    .padding(.top, 120)
                Button("Try Again") { Task { await c.load(force: true) } }
                    .buttonStyle(RowButtonStyle())
            default:
                ProgressView().controlSize(.large).padding(.top, 200).frame(maxWidth: .infinity)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !c.picks.isEmpty {
                    SectionHeader(title: "Best Picks").padding(.bottom, 12)
                    picks
                        .padding(.bottom, Theme.groupGap)
                }
                if !c.trending.isEmpty {
                    NavigationLink(value: ListRoute.trending) { SectionHeader(title: "Trending", chevron: true) }
                        .buttonStyle(.plain)
                        .padding(.bottom, 4)
                    trending
                        .padding(.bottom, Theme.groupGap)
                }
                if !c.latest.isEmpty {
                    NavigationLink(value: ListRoute.latest) { SectionHeader(title: "Latest", chevron: true) }
                        .buttonStyle(.plain)
                        .padding(.bottom, 4)
                    ForEach(Array(c.latest.prefix(12).enumerated()), id: \.element.id) { i, build in
                        latestRow(build, last: i == min(c.latest.count, 12) - 1)
                    }
                    .padding(.horizontal, Theme.margin)
                }
                if let notice = c.feedNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
                if c.buildCount > 0 {
                    Text("\(Fmt.count(c.buildCount)) builds of \(Fmt.count(c.groups.count)) apps")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .contentTransition(.numericText())
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: Best Picks

    private var picks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(model.catalogue.picks) { build in
                    NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id, fromCard: true)) {
                        BestPickCard(build: build)
                    }
                    .buttonStyle(PressScale())
                    .modifier(ZoomSource(id: build.groupKey, namespace: zoom))
                    .containerRelativeFrame(.horizontal) { w, _ in max(0, w - Theme.margin * 2 - 28) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Theme.margin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    // MARK: Trending (pages of three)

    private var trending: some View {
        let items = model.catalogue.trending
        let pages = stride(from: 0, to: items.count, by: 3).map { Array(items[$0..<min($0 + 3, items.count)]) }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                    VStack(spacing: 0) {
                        ForEach(Array(page.enumerated()), id: \.element.id) { i, item in
                            trendingRow(item, last: i == page.count - 1)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { w, _ in max(0, w - Theme.margin * 2 - 28) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Theme.margin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    @ViewBuilder private func trendingRow(_ item: TrendingItem, last: Bool) -> some View {
        if let build = item.build {
            NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
                AppRow(iconURL: build.iconURL,
                       title: model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                       subtitle: model.catalogue.variant(of: build) ?? build.version,
                       monoSubtitle: model.catalogue.variant(of: build) == nil,
                       rank: item.rank, showsSeparator: !last) {
                    RowGetButton(build: build)
                }
            }
            .buttonStyle(.plain)
        } else {
            // Not resolved yet (the full catalogue is still loading): name and rank only.
            AppRow(iconURL: nil, title: NameCleaner.base(item.trend.name),
                   subtitle: item.trend.name == NameCleaner.base(item.trend.name) ? nil : item.trend.name,
                   rank: item.rank, showsSeparator: !last) { EmptyView() }
                .redacted(reason: .placeholder)
        }
    }

    /// Latest: the variant when there is one (so two Spotify builds read differently), else version and size.
    private func latestRow(_ build: CatalogueBuild, last: Bool) -> some View {
        let variant = model.catalogue.variant(of: build)
        return NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
            AppRow(iconURL: build.iconURL,
                   title: model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                   subtitle: variant ?? [build.version, Fmt.size(build.size)].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                   monoSubtitle: variant == nil, showsSeparator: !last) {
                RowGetButton(build: build)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Full lists

struct TrendingListView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let items = model.catalogue.trending
                ForEach(items) { item in
                    if let build = item.build {
                        NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
                            AppRow(iconURL: build.iconURL,
                                   title: model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                                   subtitle: model.catalogue.variant(of: build) ?? build.version,
                                   rank: item.rank, showsSeparator: item.rank < items.count) {
                                Text(Fmt.count(item.trend.downloads))
                                    .font(Mono.font(.subheadline))
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("\(item.trend.downloads) downloads")
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, Theme.margin)
        }
        .background(Theme.canvas)
        .navigationTitle("Trending")
        .navigationBarTitleDisplayMode(.large)
    }
}

struct LatestListView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let items = model.catalogue.latest
                ForEach(Array(items.enumerated()), id: \.element.id) { i, build in
                    NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
                        AppRow(iconURL: build.iconURL,
                               title: model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                               subtitle: model.catalogue.variant(of: build) ?? build.version,
                               showsSeparator: i < items.count - 1) {
                            RowGetButton(build: build)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.margin)
        }
        .background(Theme.canvas)
        .navigationTitle("Latest")
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Motion helpers

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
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
