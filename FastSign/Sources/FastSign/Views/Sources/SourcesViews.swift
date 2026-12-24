import SwiftUI
import UIKit

/// A user source's page (its apps), pushed from Sources.
struct SourceRoute: Hashable {
    var id: String
}

/// Something asked to add a source: a link (fastsign://source?url=...) or a DEBUG lens. Add Source opens on it.
struct SourceLinkRequest: Identifiable {
    let id = UUID()
    var text: String
    var candidate: SourceCandidate? = nil
}

// MARK: - Sources side of Discover

/// Discover's second half: one shelf per source, the freshest first. Headings outside, quiet cards inside, real
/// icons as the only colour; Get is on the app page and in each icon's long-press menu.
struct SourcesHome: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @ViewState private var query = ""

    var body: some View {
        let catalogue = model.catalogue
        let sources = catalogue.sourcesByFreshness
        VStack(alignment: .leading, spacing: 0) {
            if sources.isEmpty {
                SectionHeader(title: "Add a source")
                    .padding(.bottom, 16)
                ClipboardCard(emptyState: true)
                    .padding(.horizontal, layout.margin)
            } else {
                SourceSearchField(text: $query, prompt: "Search your sources")
                    .padding(.horizontal, layout.margin)
                    .padding(.bottom, Theme.groupGap)
                if query.trimmed.isEmpty {
                    ForEach(sources) { source in
                        // A lone source gets two rows so the half isn't thin.
                        SourceShelf(source: source, apps: catalogue.newestApps(in: source.id, limit: sources.count == 1 ? 8 : 4))
                            .padding(.bottom, Theme.groupGap)
                    }
                } else {
                    SourceSearchResults(query: query.trimmed)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 24)
        .animation(Theme.smooth, value: sources)
        .task { await catalogue.refreshSources() }
    }
}

/// A source's heading (to its page) over its newest apps as 60 pt icons, four to a row, the last icon on the
/// rows' action edge.
struct SourceShelf: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    let source: SourceRecord
    let apps: [CatalogueBuild]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading.padding(.bottom, 16)
            card
        }
    }

    private var heading: some View {
        NavigationLink(value: SourceRoute(id: source.id)) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(source.name).font(.title2.bold()).lineLimit(1)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if source.problem != nil {
                    Text("Couldn't reach it")
                        .font(.subheadline)
                        .foregroundStyle(Theme.failure)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, layout.margin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .contextMenu {
            Button("Copy Link", systemImage: "doc.on.doc") { SourceText.copyLink(source) }
            Button("Remove", systemImage: "trash", role: .destructive) {
                withAnimation(Theme.smooth) { model.catalogue.removeSource(source) }
            }
        }
    }

    private var card: some View {
        let rows = stride(from: 0, to: apps.count, by: 4).map { Array(apps[$0..<min($0 + 4, apps.count)]) }
        return VStack(spacing: 16) {
            if rows.isEmpty {
                Text("This source has no apps right now.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(rows.indices, id: \.self) { r in
                // Four equal columns, so every label keeps clear of the card's edge however long the name.
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<4, id: \.self) { i in
                        Group {
                            if i < rows[r].count { cell(rows[r][i]) } else { Color.clear.frame(height: 60) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, -8)
        // A source that didn't answer still shows its last copy, dimmed; the heading says why.
        .opacity(source.problem == nil ? 1 : 0.45)
        .quietCard(margin: layout.margin)
    }

    private func cell(_ upload: CatalogueBuild) -> some View {
        let catalogue = model.catalogue
        let build = catalogue.current(upload)
        let name = catalogue.displayName(for: build.groupKey, fallback: NameCleaner.base(build.rawName))
        let choice = model.installedChoice(for: build)
        let action = model.pageAction(for: build, choice: choice)
        return NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
            VStack(spacing: 6) {
                AppIcon(url: catalogue.iconURL(for: build), size: 60)
                Text(name).font(.footnote).lineLimit(1).padding(.horizontal, 6)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(name)
        .contextMenu {
            Button(action.title ?? "Get", systemImage: "arrow.down.circle") {
                model.perform(action, build: build, choice: choice)
            }
            .disabled(action == .blocked || action == .progress)
        }
    }
}

/// A source's icon. One without an icon shows its first four apps as a folder, which reads as "a collection of
/// these", never a letter.
struct SourceIcon: View {
    let url: URL?
    var apps: [URL] = []
    var size: CGFloat = 40

    var body: some View {
        Group {
            if url != nil || apps.isEmpty {
                AppIcon(url: url, size: size)
            } else {
                let inset = size * 0.125, gap = size * 0.07
                let tile = (size - inset * 2 - gap) / 2
                ZStack {
                    Squircle().fill(Theme.raised)
                    Grid(horizontalSpacing: gap, verticalSpacing: gap) {
                        ForEach(0..<2, id: \.self) { r in
                            GridRow {
                                ForEach(0..<2, id: \.self) { c in
                                    let i = r * 2 + c
                                    if i < apps.count { AppIcon(url: apps[i], size: tile) } else { Color.clear.frame(width: tile, height: tile) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum SourceDates {
    /// 14:05 today, else 3 Dec (Mono-friendly digits; no relative words to translate).
    static func short(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM"
        return formatter.string(from: date)
    }

    /// A build's yyyy-MM-dd date as 3 Dec.
    static func day(_ ymd: String) -> String? {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: ymd) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }
}
