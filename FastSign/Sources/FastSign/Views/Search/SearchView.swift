import SwiftUI

/// Keyword search over clean app names and raw build names, across every source.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [AppGroup] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    EmptyState(title: "Search every source",
                               message: model.catalogue.groups.isEmpty
                                   ? "Loading the catalogue."
                                   : "\(Fmt.count(model.catalogue.groups.count)) apps, \(Fmt.count(model.catalogue.buildCount)) builds.")
                        .padding(.top, 140)
                } else if results.isEmpty {
                    EmptyState(title: "No results", message: model.catalogue.fullyLoaded ? nil : "Still loading the full catalogue.")
                        .padding(.top, 140)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, group in
                            row(group, last: i == results.count - 1)
                        }
                    }
                    .padding(.horizontal, Theme.margin)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Theme.canvas)
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Apps and builds")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .task(id: "\(query)|\(model.catalogue.buildCount)") {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                results = model.catalogue.search(query)
            }
        }
    }

    private func row(_ group: AppGroup, last: Bool) -> some View {
        let newest = group.builds.first(where: { $0.pickNote != nil }) ?? group.newest
        let count = group.builds.count
        return NavigationLink(value: AppRoute(groupKey: group.id, buildID: newest.id)) {
            AppRow(iconURL: group.iconURL, title: group.name,
                   subtitle: count == 1 ? (NameCleaner.variant(newest, groupName: group.name) ?? newest.version) : "\(count) builds",
                   showsSeparator: !last) {
                RowGetButton(build: newest)
            }
        }
        .buttonStyle(.plain)
    }
}
