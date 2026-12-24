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

/// A search field inside a page, for what is on that page. Search has its own tab for everything.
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

/// What the user's sources have for `query`: sources with that name, then apps, each saying which source it's from.
private struct SourceSearchResults: View {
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

/// Searching what the user's sources list. The rows are made once per change to the sources, not for every letter:
/// folding thousands of names takes a moment.
@MainActor
private final class SourceQuery {
    struct Key: Equatable {
        var query: String
        var version: Int
    }
    private var rows: [SourceSearch.Source] = []
    private var version: Int?

    /// nil when a newer letter came first. `source`: just this one, with no limit on what's found.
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

// MARK: - One source

struct SourceAppsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let sourceID: String
    @ViewState private var confirmRemove = false
    @ViewState private var showTitle = false
    @ViewState private var query = ""
    @ViewState private var search = SourceQuery()
    /// What matches `searched`; nil until something is typed.
    @ViewState private var found: [CatalogueBuild]?
    @ViewState private var searched = ""

    var body: some View {
        Group {
            if let source = model.catalogue.sources.first(where: { $0.id == sourceID }) {
                content(source)
            } else {
                EmptyState(title: "Source removed").frame(maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ source: SourceRecord) -> some View {
        let catalogue = model.catalogue
        let page = catalogue.page(source.id)
        let apps = page.apps
        let query = query.trimmed
        let shown = query.isEmpty ? apps : found ?? apps
        let skipped = catalogue.sourceSkipped[source.id] ?? []
        let icons = apps.prefix(4).compactMap { catalogue.iconURL(for: catalogue.current($0)) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceHero(name: source.name, iconURL: source.iconURL, apps: icons, url: source.url) {
                    VStack(spacing: 4) {
                        if let problem = source.problem {
                            Text(problem + " Showing the last copy.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.failure)
                                .multilineTextAlignment(.center)
                        }
                        if catalogue.gathers(source.url) {
                            Text("FastSign already includes this source.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .padding(.horizontal, layout.margin)
                FactStrip(facts: facts(source, page: page), fill: .clear)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                if apps.isEmpty {
                    Text("This source has no apps right now.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, layout.margin)
                } else {
                    // A short list is quicker to read than to search.
                    if apps.count > 12 {
                        SourceSearchField(text: $query, prompt: "Search \(source.name)")
                            .padding(.horizontal, layout.margin)
                            .padding(.bottom, Theme.margin)
                    }
                    if shown.isEmpty {
                        Text("Nothing here matches \u{201C}\(searched)\u{201D}.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, layout.margin)
                    } else {
                        SourceAppList(apps: shown)
                            .id(query.isEmpty ? "" : searched)
                            .rowCard(margin: layout.margin)
                    }
                }
                if !skipped.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(skipped.count == 1 ? "1 app here couldn't be read, so it's left out."
                                                : "\(skipped.count) apps here couldn't be read, so they're left out.")
                        Text(skipped.prefix(12).map(\.name).joined(separator: ", "))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.immediately)
        .modifier(TitleOnScroll(show: $showTitle, threshold: 200))
        .background {
            // The app page's glow, from the source's icon or, without one, its first app's.
            PaletteReader(url: source.iconURL ?? icons.first) { IconGlow(palette: $0) }
        }
        .refreshable { await catalogue.refreshSources(force: true, only: [source.id]) }
        .task(id: SourceQuery.Key(query: query, version: catalogue.sourceRowsVersion)) {
            guard !query.isEmpty else { return found = nil }
            guard let hits = await search.run(query, in: catalogue, source: source.id) else { return }
            (found, searched) = (hits, query)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(source.name).font(.headline).lineLimit(1)
                    .opacity(showTitle ? 1 : 0)
                    .accessibilityHidden(!showTitle)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Copy Link", systemImage: "doc.on.doc") { SourceText.copyLink(source) }
                    Button("Remove Source", systemImage: "trash", role: .destructive) { confirmRemove = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove \(source.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Source", role: .destructive) {
                dismiss()
                catalogue.removeSource(source)
            }
        } message: {
            Text("Its apps leave Discover and Search. Apps you've installed stay.")
        }
    }

    private func facts(_ source: SourceRecord, page: SourcePage) -> [FactStrip.Fact] {
        var facts = [FactStrip.Fact(label: "Apps", value: "\(page.apps.count)")]
        if let newest = SourceDates.day(page.newestDay) {
            facts.append(.init(label: "Newest", value: newest))
        }
        if let checked = source.refreshedAt {
            facts.append(.init(label: "Checked", value: SourceDates.short(checked)))
        }
        return facts
    }

}

/// A source's apps, a few hundred at a time: a list with tens of thousands of rows takes a moment to lay out each time it
/// changes, and nobody scrolls that far.
private struct SourceAppList: View {
    @Environment(AppModel.self) private var model
    let apps: [CatalogueBuild]
    @ViewState private var limit = Self.step
    private static let step = 300

    var body: some View {
        let shown = apps.prefix(limit)
        let last = shown.last?.id
        // Well before the end, so the rest is there by the time it's scrolled to.
        let near = limit < apps.count ? shown.dropLast(Self.step / 3).last?.id : nil
        LazyVStack(spacing: 0) {
            ForEach(shown) { upload in
                row(upload, last: upload.id == last)
                    .onAppear { if upload.id == near || (near != nil && upload.id == last) { limit += Self.step } }
            }
        }
    }

    /// The newest build on the app's line from any source, as every list does (AppGroup.freshest(like:)).
    private func row(_ upload: CatalogueBuild, last: Bool) -> some View {
        let catalogue = model.catalogue
        let build = catalogue.current(upload)
        return BuildRow(build: build,
                        subtitle: SourceText.subtitle(build, in: catalogue, showSource: build.sourceID != upload.sourceID),
                        showsSeparator: !last) {
            RowGetButton(build: build)
        }
    }
}

/// A source as an app page opens: its icon centred, the name, the host, and whatever line the page adds.
private struct SourceHero<Detail: View>: View {
    let name: String
    let iconURL: URL?
    var apps: [URL] = []
    let url: URL
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        VStack(spacing: 6) {
            SourceIcon(url: iconURL, apps: apps, size: 112)
                .padding(.bottom, 10)
            Text(name)
                .font(.title.bold())
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(url.host() ?? url.absoluteString)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            detail()
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

enum SourceText {
    /// Row subtitles for source builds: "1.10.0 · Nightfall Repo".
    @MainActor
    static func subtitle(_ build: CatalogueBuild, in catalogue: CatalogueStore, showSource: Bool) -> String {
        let base = catalogue.variant(of: build) ?? build.version
        guard showSource, !build.sourceName.isEmpty else { return base }
        let source = build.sourceID != nil ? build.sourceName : FastSignFeeds.sourceName
        return base.isEmpty ? source : base + " \u{00B7} " + source
    }

    /// Copies the source's link; the clipboard card then leaves that copy alone, since the source is already added.
    @MainActor
    static func copyLink(_ source: SourceRecord) {
        UIPasteboard.general.url = source.url
        SourceClipboard.shared.settle()
    }

    /// "12 apps", the number in Mono.
    static func appCount(_ count: Int, style: Font.TextStyle = .subheadline) -> Text {
        Text("\(count)").font(Mono.font(style)) + Text(count == 1 ? " app" : " apps")
    }
}

// MARK: - Add Source

/// Paste or type a link, or several, FastSign checks them, then shows what it found before anything is added.
struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: SourceLinkRequest? = nil
    @AppStorage(DiscoverSide.storageKey) private var side = DiscoverSide.fastSign

    enum Stage { case entering, checking, ready(SourceCandidate), several }
    @ViewState private var stage: Stage = .entering
    @ViewState private var text = ""
    @ViewState private var problem: SourceProblem?
    @ViewState private var finds: [SourceFind] = []
    @ViewState private var finding: Task<Void, Never>?
    @ViewState private var clipboardHasText = false
    /// How much of a big source has come in, in bytes.
    @ViewState private var received = 0
    @ViewState private var detent: PresentationDetent = .medium
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch stage {
                case .entering: entering
                case .checking: checking
                case .ready(let candidate): ready(candidate)
                case .several:
                    SourceFindsList(finds: $finds) { add($0) }
                }
            }
            .background(Theme.sheet)
            .navigationTitle(finds.isEmpty ? "Add Source" : "Add Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
                if case .several = stage {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Edit") {
                            finding?.cancel()
                            withAnimation(Theme.smooth) { stage = .entering; finds = [] }
                        }
                        .accessibilityLabel("Edit links")
                    }
                }
            }
        }
        .onDisappear { finding?.cancel() }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackground(Theme.sheet)
        .onAppear(perform: start)
    }

    private func start() {
        clipboardHasText = UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs
        if let candidate = request?.candidate {
            text = candidate.url.absoluteString
            stage = .ready(candidate)
            detent = .large
        } else if let requested = request?.text, !requested.isEmpty {
            text = requested
            check()
        } else {
            focused = true
        }
    }

    // MARK: Entering

    private var entering: some View {
        Form {
            Section {
                TextField("Source link", text: $text, prompt: Text("https://example.com/apps.json"), axis: .vertical)
                    .lineLimit(1...8)
                    .font(Mono.font(.body))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.go)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Source link")
                if text.isEmpty && clipboardHasText {
                    // The system paste control reads the clipboard only when tapped, so iOS never asks to allow it.
                    PasteButton(payloadType: String.self) { strings in
                        guard let pasted = strings.first else { return }
                        Task { @MainActor in
                            text = pasted
                            check()
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .frame(minHeight: 44)
                }
            } footer: {
                if let problem {
                    Text(problem.message)
                        .foregroundStyle(Theme.failure)
                        .accessibilityLabel("Problem: \(problem.message)")
                } else {
                    Text("Links from AltStore, SideStore and Feather work too. You can paste several at once.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Continue", enabled: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: check)
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
        }
        .onChange(of: text) { old, new in
            problem = nil
            // The field grows for a pasted list, so Go types a new line instead of submitting.
            if focused, new.count == old.count + 1, new.filter(\.isNewline).count > old.filter(\.isNewline).count {
                text = old
                check()
            }
        }
    }

    private var checking: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Checking the source")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if case .success(let url) = SourceLink.parse(text) {
                Text(url.host() ?? "")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            // Only a big one takes long enough to wonder about.
            if received > 5_000_000 {
                Text(Fmt.size(Int64(received)))
                    .font(Mono.font(.footnote))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func check() {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        if case .checking = stage { return }
        problem = nil
        focused = false
        let links = SourceLink.all(in: link)
        if links.count > 1 { return find(links) }
        received = 0
        withAnimation(Theme.smooth) { stage = .checking }
        Task {
            let result = await model.catalogue.checkSource(link) { received = $0 }
            withAnimation(Theme.smooth) {
                switch result {
                case .success(let candidate):
                    stage = .ready(candidate)
                    detent = .large
                case .failure(let failure):
                    problem = failure
                    stage = .entering
                }
            }
        }
    }

    /// Checks every pasted link, four at a time. Each row fills in as its answer lands.
    private func find(_ links: [SourceLink.Pasted]) {
        withAnimation(Theme.smooth) {
            finds = links.map(SourceFind.init)
            stage = .several
            detent = .large
        }
        let catalogue = model.catalogue
        let due = finds.filter { $0.state == .checking }.map { (id: $0.id, link: $0.link) }
        finding?.cancel()
        finding = Task {
            await withTaskGroup(of: (String, Result<SourceCandidate, SourceProblem>).self) { group in
                var next = 0
                func start(_ item: (id: String, link: String)) {
                    group.addTask { (item.id, await catalogue.checkSource(item.link)) }
                }
                while next < min(4, due.count) { start(due[next]); next += 1 }
                while let (id, result) = await group.next() {
                    if Task.isCancelled { return group.cancelAll() }
                    if let i = finds.firstIndex(where: { $0.id == id }) {
                        withAnimation(Theme.smooth) { finds[i].land(result, gathered: catalogue.gathers) }
                    }
                    if next < due.count { start(due[next]); next += 1 }
                }
            }
        }
    }

    // MARK: Ready

    /// The source as its page will look, with its first apps, before anything is added.
    private func ready(_ candidate: SourceCandidate) -> some View {
        let parsed = candidate.parsed
        let shown = Array(parsed.rows.prefix(5))
        let gathered = model.catalogue.gathers(candidate.url)
        let more = max(0, parsed.appCount - shown.count)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceHero(name: parsed.name, iconURL: parsed.iconURL, apps: shown.prefix(4).compactMap(\.iconURL),
                           url: candidate.url) {
                    SourceText.appCount(parsed.appCount)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 24)

                // Before the list, so it's read before anyone scrolls to Add Source.
                if gathered { AlreadyIncludedNote().padding(.bottom, 20) }

                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, build in
                        // Clean names as rows show them ("Stremio-2.0.7" -> Stremio), the tweak or version under it.
                        let title = model.catalogue.displayName(for: build.groupKey, fallback: NameCleaner.base(build.rawName))
                        AppRow(iconURL: build.iconURL, title: title,
                               subtitle: NameCleaner.variant(build, groupName: title) ?? build.version,
                               showsSeparator: i < shown.count - 1 || more > 0) { EmptyView() }
                            .accessibilityElement(children: .combine)
                    }
                    if more > 0 {
                        // The last row of the list, on the rows' text column.
                        (Text("\(more)").font(Mono.font(.subheadline)) + Text(more == 1 ? " more app" : " more apps"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, ThumbMetrics.rowIcon + 12)
                            .padding(.top, 12).padding(.bottom, 8)
                    }
                }
                // Rows leave 8 pt above their icons; 6 more makes it 14, matching the gap under the last line.
                .padding(.vertical, 6)
                .quietCard(margin: 0)

                VStack(alignment: .leading, spacing: 12) {
                    if !parsed.skipped.isEmpty {
                        PreviewNote(symbol: "minus.circle",
                                    text: parsed.skipped.count == 1 ? "1 app in it couldn't be read and will be left out."
                                        : "\(parsed.skipped.count) apps in it couldn't be read and will be left out.")
                    }
                    if !gathered {
                        PreviewNote(symbol: "checkmark.shield",
                                    text: "Its apps join Discover and Search, marked with the source's name. Only add sources you trust.")
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 16)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background {
            PaletteReader(url: parsed.iconURL ?? shown.first?.iconURL) { IconGlow(palette: $0) }
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Add Source") { add([candidate]) }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
        }
    }

    /// Adds them and lands on Discover's Sources side, where the new shelf is on top: that teaches where sources
    /// live the moment it matters.
    private func add(_ candidates: [SourceCandidate]) {
        guard !candidates.isEmpty else { return dismiss() }
        model.catalogue.addSources(candidates)
        SourceClipboard.shared.settle()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
        model.tab = .browse
        model.browsePath = NavigationPath()
        side = .sources
    }
}

/// One of several pasted links: what FastSign found there, and whether to add it.
struct SourceFind: Identifiable {
    enum State: Equatable {
        case checking, found, failed(SourceProblem)
    }
    /// The link as pasted, which also tells two rows apart.
    let id: String
    var link: String { id }
    let host: String
    var state = State.checking
    var candidate: SourceCandidate?
    /// FastSign's own catalogue already has its apps, so it starts unticked.
    var gathered = false
    var chosen = false

    init(_ pasted: SourceLink.Pasted) {
        id = pasted.text
        switch pasted.result {
        case .success(let url): host = url.host() ?? pasted.text
        case .failure(let problem):
            host = pasted.text
            state = .failed(problem)
        }
    }

    @MainActor mutating func land(_ result: Result<SourceCandidate, SourceProblem>, gathered: (URL) -> Bool) {
        switch result {
        case .success(let found):
            candidate = found
            state = .found
            self.gathered = gathered(found.url)
            chosen = !self.gathered
        case .failure(let problem): state = .failed(problem)
        }
    }
}

/// Several links at once: a row each, ticked when it can be added, and one button for all of them.
private struct SourceFindsList: View {
    @Binding var finds: [SourceFind]
    let add: ([SourceCandidate]) -> Void

    var body: some View {
        let chosen = finds.filter(\.chosen).compactMap(\.candidate)
        let checking = finds.contains { $0.state == .checking }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 0) {
                    ForEach($finds) { $find in
                        SourceFindRow(find: $find, last: find.id == finds.last?.id)
                    }
                }
                .padding(.vertical, 4)
                .quietCard(margin: 0)
                PreviewNote(symbol: "checkmark.shield",
                            text: "Their apps join Discover and Search, marked with the source's name. Only add sources you trust.")
                    .padding(.horizontal, Theme.margin)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: checking ? "Checking" : chosen.isEmpty ? "Done" : chosen.count == 1 ? "Add 1 Source" : "Add \(chosen.count) Sources",
                          enabled: !checking) { add(chosen) }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
        }
    }
}

private struct SourceFindRow: View {
    @Binding var find: SourceFind
    let last: Bool

    var body: some View {
        Button { if find.candidate != nil { find.chosen.toggle() } } label: {
            HStack(spacing: 12) {
                SourceIcon(url: find.candidate?.parsed.iconURL,
                           apps: find.candidate?.parsed.rows.prefix(4).compactMap(\.iconURL) ?? [], size: 44)
                    .opacity(find.candidate == nil ? 0.4 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(find.candidate?.parsed.name ?? find.host)
                        .font(.body)
                        .foregroundStyle(find.candidate == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                switch find.state {
                case .checking: ProgressView()
                case .found:
                    Image(systemName: find.chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(find.chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                case .failed: EmptyView()
                }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { if !last { RowSeparator(leadingInset: 56) } }
        }
        .buttonStyle(.plain)
        // Not disabled(): that dims the row, and why a link didn't work should read clearly.
        .allowsHitTesting(find.candidate != nil)
        .accessibilityElement(children: .combine)
        .accessibilityRemoveTraits(find.candidate == nil ? .isButton : [])
        .accessibilityAddTraits(find.chosen ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        switch find.state {
        case .checking: Text("Checking")
        case .failed(let problem):
            Text(problem.message)
                .foregroundStyle(problem == .duplicate || problem == .builtIn ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.failure))
        case .found:
            if find.gathered { Text("FastSign already includes this source.") }
            else { SourceText.appCount(find.candidate?.parsed.appCount ?? 0) }
        }
    }
}

/// Amber, ahead of the list: adding a source FastSign already gathers only repeats apps people can already get.
private struct AlreadyIncludedNote: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.body.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text("FastSign already includes this source").font(.subheadline.weight(.semibold))
                Text("Its apps are in Discover and Search.").font(.subheadline).opacity(0.75)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.caution)
        .padding(.horizontal, Theme.margin)
        .padding(.vertical, 14)
        .background(Theme.caution.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A quiet line under the list with a symbol in a fixed column, so separate notes read as separate.
private struct PreviewNote: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).frame(width: 18)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}
