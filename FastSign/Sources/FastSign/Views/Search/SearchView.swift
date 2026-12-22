import SwiftUI

/// Search across every source, one row per app.
///
/// iOS 26+: when bottom tabs are showing (iPhone, or compact iPad), the field lives in the tab bar and RootView
/// activates it on selection. In a regular iPad window (sidebar or top bar), SearchView keeps its navigation bar
/// visible with a permanently shown drawer field. Before 26 the field sits in this page's navigation bar.
/// Before typing: recent searches and the feed's categories. While typing: the catalogue's app groups, matched by
/// name, developer, tweak and bundle ID (SearchIndex), each app once with its build lines as a quiet second line.
struct SearchView: View {
    /// True on iPhone and compact iPad (bottom tab bar); false on regular iPad (sidebar or top bar).
    var bottomTabs = true
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @ViewState private var hits: [SearchHit] = []
    @ViewState private var searched = ""
    @ViewState private var path = NavigationPath()

    private var trimmed: String { model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The bottom tab bar holds the search field (iOS 26+ with bottom tabs only).
    private var fieldInTabBar: Bool {
        if #available(iOS 26, *) { return bottomTabs }
        return false
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if fieldInTabBar { PageHeader(title: "Search", closesSearch: true) }
                    content
                }
                // A scroll view is only as wide as its content, so one short line would leave the canvas as a stripe
                // down the middle of an iPad.
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Theme.canvas)
            .navigationTitle("Search")
            .modifier(PageSearchField(inTabBar: fieldInTabBar))
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .navigationDestination(for: CategoryRoute.self) { route in
                CategoryPageView(slug: route.slug) { next in
                    if !path.isEmpty { path.removeLast() }
                    path.append(CategoryRoute(slug: next))
                }
            }
            .onChange(of: model.pendingSearchRoute) { _, route in
                guard let route else { return }
                model.pendingSearchRoute = nil
                path.append(route)
            }
            .onChange(of: path.count) { old, new in
                // Opening a result is what makes a search worth remembering.
                if new > old, !trimmed.isEmpty { model.recentSearches.add(trimmed) }
            }
            .task(id: "\(trimmed)|\(model.catalogue.buildCount)|\(model.catalogue.groupsComplete)") {
                let query = trimmed
                guard !query.isEmpty else { hits = []; searched = ""; return }
                // A short debounce: a newer keystroke cancels this task (and the scan below) before it lands.
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                let found = await model.catalogue.search(query)
                guard !Task.isCancelled else { return }
                hits = found
                searched = query
            }
        }
        .modifier(TabSearchField(inTabBar: fieldInTabBar))
    }

    @ViewBuilder private var content: some View {
        if trimmed.isEmpty {
            BeforeTyping()
                .padding(.top, 8)
        } else if !hits.isEmpty {
            // The last results stay up while the next keystroke's search runs: no skeleton flash per letter.
            results
        } else if searched == trimmed, model.catalogue.groupsComplete {
            Text("No apps match \u{201C}\(trimmed)\u{201D}.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, layout.margin)
                .padding(.top, 16)
        } else {
            skeleton
        }
    }

    private var results: some View {
        LazyVStack(spacing: 0) {
            ForEach(hits) { hit in
                ResultRow(hit: hit, last: hit.id == hits.last?.id)
            }
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 8)
    }

    private var skeleton: some View {
        VStack(spacing: 0) { ForEach(0..<6, id: \.self) { _ in SkeletonRow() } }
            .padding(.horizontal, layout.margin)
            .padding(.top, 8)
    }
}

/// iOS 26+: `.searchable` stays on SearchView's NavigationStack regardless of window width so resizing on iPad never
/// changes the stack's structural identity. Bottom tabs take automatic tab-bar placement; sidebar / top-bar windows
/// keep a permanently visible navigation-bar drawer field.
private struct TabSearchField: ViewModifier {
    @Environment(AppModel.self) private var model
    let inTabBar: Bool

    func body(content: Content) -> some View {
        @Bindable var model = model
        if #available(iOS 26, *) {
            content
                .searchable(
                    text: $model.searchQuery,
                    placement: inTabBar ? .automatic : .navigationBarDrawer(displayMode: .always),
                    prompt: SearchPrompt.text
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(of: .search) { model.recentSearches.add(model.searchQuery) }
        } else {
            content
        }
    }
}

/// Before iOS 26 the search tab has no field of its own in the tab bar: the page carries it. On iOS 26+, the nav bar
/// stays hidden only while the bottom tab bar holds the field; on regular iPad it stays visible to host the drawer.
private struct PageSearchField: ViewModifier {
    @Environment(AppModel.self) private var model
    let inTabBar: Bool

    func body(content: Content) -> some View {
        @Bindable var model = model
        if #available(iOS 26, *) {
            // Inline for the same reason as Discover: a hidden large title breaks the bounce at the top.
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(inTabBar ? .hidden : .visible, for: .navigationBar)
        } else {
            content
                .searchable(text: $model.searchQuery, prompt: SearchPrompt.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(of: .search) { model.recentSearches.add(model.searchQuery) }
        }
    }
}

enum SearchPrompt {
    static let text = "Apps, tweaks and developers"
}

/// One app, whatever its sources and build lines: the build it installs (the installed copy's line, else the
/// line the query named, else its usual pick) decides Get, Update or Open.
private struct ResultRow: View {
    @Environment(AppModel.self) private var model
    let hit: SearchHit
    let last: Bool

    var body: some View {
        let group = hit.group
        let build = model.rowBuild(for: group, line: hit.line)
        NavigationLink(value: AppRoute(groupKey: group.id, buildID: build.id)) {
            AppRow(iconURL: group.iconURL ?? build.iconURL, title: group.name,
                   subtitle: model.linesText(for: group, showing: build), showsSeparator: !last) {
                RowGetButton(build: build)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Recent searches (this phone only, clearable) and the feed's categories. No most downloaded list: Discover has that.
private struct BeforeTyping: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout

    var body: some View {
        let recents = model.recentSearches.items
        let shelves = model.catalogue.tabShelves
        VStack(alignment: .leading, spacing: Theme.groupGap) {
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Recent").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Button("Clear") { withAnimation(Theme.smooth) { model.recentSearches.clear() } }
                            .font(.body)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Clear recent searches")
                    }
                    .padding(.horizontal, layout.margin)
                    VStack(spacing: 0) {
                        ForEach(Array(recents.enumerated()), id: \.element) { i, query in
                            Button { model.searchQuery = query } label: {
                                SuggestionLabel(symbol: "magnifyingglass", title: query, chevron: false,
                                                last: i == recents.count - 1)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                    model.recentSearches.remove(query)
                                }
                            }
                            .accessibilityLabel("Recent search, \(query)")
                            .accessibilityAction(named: "Remove") { model.recentSearches.remove(query) }
                        }
                    }
                    .padding(.horizontal, layout.margin)
                }
            }
            if !shelves.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "Categories")
                    VStack(spacing: 0) {
                        ForEach(Array(shelves.enumerated()), id: \.element.id) { i, shelf in
                            NavigationLink(value: CategoryRoute(slug: shelf.id)) {
                                SuggestionLabel(symbol: shelf.symbol, title: shelf.label, chevron: true, last: i == shelves.count - 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, layout.margin)
                }
            }
            if recents.isEmpty && shelves.isEmpty {
                Text("Search every app and tweak in your sources.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, layout.margin)
            }
        }
    }
}

/// 52 pt rows, symbol in a 28 pt column so the words line up, hairline under all but the last.
private struct SuggestionLabel: View {
    let symbol: String
    let title: String
    let chevron: Bool
    let last: Bool
    @ScaledMetric(relativeTo: .body) private var symbolColumn: CGFloat = 28

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: symbolColumn)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if !last { RowSeparator(leadingInset: symbolColumn + 12) }
        }
    }
}
