import SwiftUI

/// Keyword search over clean app names and raw build names, across every source.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @State private var query = ""
    @State private var results: [AppGroup] = []
    @State private var searched = ""

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            ScrollView {
                if trimmed.isEmpty {
                    suggestions
                } else if results.isEmpty, searched == trimmed {
                    ContentUnavailableView.search(text: trimmed)
                        .padding(.top, 80)
                } else if results.isEmpty {
                    skeleton
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { group in
                            row(group, last: group.id == results.last?.id)
                        }
                    }
                    .padding(.horizontal, layout.margin)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Theme.canvas)
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Apps and builds")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .task(id: "\(trimmed)|\(model.catalogue.buildCount)") {
                let q = trimmed
                guard !q.isEmpty else { results = []; searched = ""; return }
                // Debounce: a newer keystroke cancels this task (and the search below) before it lands.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let found = await model.catalogue.search(q)
                guard !Task.isCancelled else { return }
                results = found
                searched = q
            }
        }
    }

    /// Before typing: what people are getting right now, so the tab is never a blank page.
    @ViewBuilder private var suggestions: some View {
        let items = model.catalogue.trending.prefix(8).filter { $0.build != nil }
        if items.isEmpty {
            skeleton
        } else {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Trending").padding(.bottom, 4)
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        if let build = item.build {   // already the newest on its line (TrendingItem.resolved)
                            NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
                                AppRow(iconURL: model.catalogue.iconURL(for: build),
                                       title: model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                                       subtitle: model.catalogue.variant(of: build) ?? build.version,
                                       showsSeparator: item.id != items.last?.id) {
                                    RowGetButton(build: build)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, layout.margin)
            }
            .padding(.top, 8)
        }
    }

    private var skeleton: some View {
        VStack(spacing: 0) { ForEach(0..<6, id: \.self) { _ in SkeletonRow() } }
            .padding(.horizontal, layout.margin)
            .padding(.top, 8)
    }

    private func row(_ group: AppGroup, last: Bool) -> some View {
        let newest = group.rowBuild
        // The build Get installs, named the same way as everywhere else (not a raw build count).
        return NavigationLink(value: AppRoute(groupKey: group.id, buildID: newest.id)) {
            AppRow(iconURL: group.iconURL ?? newest.iconURL, title: group.name,
                   // A build from one of the user's sources says which.
                   subtitle: SourceText.subtitle(newest, in: model.catalogue, showSource: newest.sourceID != nil),
                   showsSeparator: !last) {
                RowGetButton(build: newest)
            }
        }
        .buttonStyle(.plain)
    }
}
