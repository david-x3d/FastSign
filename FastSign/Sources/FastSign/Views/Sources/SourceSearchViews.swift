import SwiftUI

/// Searches just this page. The Search tab is for everything.
struct SourceSearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(.body)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -12)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(Theme.quietCard, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { focused = true }
    }
}

/// What your sources have: the sources themselves first, then their apps.
struct SourceSearchResults: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    let query: String
    @ViewState private var search = SourceQuery()
    @ViewState private var found: [CatalogueBuild] = []
    @ViewState private var searched: String?

    var body: some View {
        let catalogue = model.catalogue
        let words = SearchIndex.words(SearchIndex.fold(query))
        let sources = catalogue.sourcesByFreshness.filter { source in
            let name = SearchIndex.fold(source.name)
            return !words.isEmpty && words.allSatisfy(name.contains)
        }
        VStack(alignment: .leading, spacing: 0) {
            if !sources.isEmpty {
                VStack(spacing: 0) {
                    ForEach(sources) { source in
                        NavigationLink(value: SourceRoute(id: source.id)) {
                            HStack(spacing: 12) {
                                SourceIcon(url: source.iconURL, apps: catalogue.newestApps(in: source.id, limit: 4)
                                    .compactMap { catalogue.iconURL(for: catalogue.current($0)) }, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.name).font(.body).lineLimit(1)
                                    SourceText.appCount(source.appCount).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.forward")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .rowCard(margin: layout.margin)
                .padding(.bottom, Theme.margin)
            }
            if !found.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(found) { build in
                        BuildRow(build: build, subtitle: SourceText.subtitle(build, in: catalogue, showSource: true),
                                 showsSeparator: build.id != found.last?.id) {
                            RowGetButton(build: build)
                        }
                    }
                }
                .rowCard(margin: layout.margin)
            } else if sources.isEmpty, searched == query {
                Text("Nothing in your sources matches \u{201C}\(query)\u{201D}.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, layout.margin)
            }
        }
        .task(id: SourceQuery.Key(query: query, version: catalogue.sourceRowsVersion)) {
            guard let hits = await search.run(query, in: catalogue) else { return }
            // Two uploads can stand for the same build.
            var seen = Set<String>()
            found = hits.map(catalogue.current).filter { seen.insert($0.id).inserted }
            searched = query
        }
    }
}

/// Searches your sources. The list gets made once and not for every letter, because that takes a moment.
@MainActor
final class SourceQuery {
    struct Key: Equatable {
        var query: String
        var version: Int
    }
    private var rows: [SourceSearch.Source] = []
    private var version: Int?

    /// nil if you've typed something else since. `source` only searches that one, without a limit.
    func run(_ query: String, in catalogue: CatalogueStore, source: String? = nil) async -> [CatalogueBuild]? {
        let wanted = catalogue.sourceRowsVersion
        if version != wanted {
            let made = await catalogue.sourceSearchRows(only: source)
            guard !Task.isCancelled else { return nil }
            (rows, version) = (made, wanted)
        }
        let rows = rows
        let task = Task.detached(priority: .userInitiated) {
            SourceSearch.find(query, in: rows, limit: source == nil ? 200 : .max).map(\.build)
        }
        let hits = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return Task.isCancelled ? nil : hits
    }
}
