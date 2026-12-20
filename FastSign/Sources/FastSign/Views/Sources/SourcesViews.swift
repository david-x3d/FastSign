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
                ForEach(sources) { source in
                    // A lone source gets two rows so the half isn't thin.
                    SourceShelf(source: source, apps: catalogue.newestApps(in: source.id, limit: sources.count == 1 ? 8 : 4))
                        .padding(.bottom, Theme.groupGap)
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
        let name = catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName))
        let state = model.getState(bundleID: build.bundleID, version: build.version)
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
            Button(state == .update ? "Update" : state == .open ? "Open" : "Get", systemImage: "arrow.down.circle") {
                model.perform(state, build: build)
            }
            .disabled(state == .blocked || state == .progress)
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
    @State private var confirmRemove = false
    @State private var showTitle = false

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
        .toolbar(.visible, for: .tabBar)
    }

    private func content(_ source: SourceRecord) -> some View {
        let catalogue = model.catalogue
        let apps = catalogue.sourceApps(source.id)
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
                FactStrip(facts: facts(source, apps: apps), fill: .clear)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                if apps.isEmpty {
                    Text("This source has no apps right now.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, layout.margin)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.element.id) { i, upload in
                            row(upload, last: i == apps.count - 1)
                        }
                    }
                    .rowCard(margin: layout.margin)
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
        .modifier(TitleOnScroll(show: $showTitle, threshold: 200))
        .background {
            // The app page's glow, from the source's icon or, without one, its first app's.
            PaletteReader(url: source.iconURL ?? icons.first) { IconGlow(palette: $0) }
        }
        .refreshable { await catalogue.refreshSources(force: true, only: [source.id]) }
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

    private func facts(_ source: SourceRecord, apps: [CatalogueBuild]) -> [FactStrip.Fact] {
        var facts = [FactStrip.Fact(label: "Apps", value: "\(apps.count)")]
        if let newest = apps.map(\.date).max().flatMap(SourceDates.day) {
            facts.append(.init(label: "Newest", value: newest))
        }
        if let checked = source.refreshedAt {
            facts.append(.init(label: "Checked", value: SourceDates.short(checked)))
        }
        return facts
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

/// Paste or type a link, FastSign checks it, then shows what it found before anything is added.
struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: SourceLinkRequest? = nil
    @AppStorage(DiscoverSide.storageKey) private var side = DiscoverSide.fastSign

    enum Stage { case entering, checking, ready(SourceCandidate) }
    @State private var stage: Stage = .entering
    @State private var text = ""
    @State private var problem: SourceProblem?
    @State private var clipboardHasText = false
    @State private var detent: PresentationDetent = .medium
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch stage {
                case .entering: entering
                case .checking: checking
                case .ready(let candidate): ready(candidate)
                }
            }
            .background(Theme.sheet)
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
            }
        }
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
                TextField("Source link", text: $text, prompt: Text("https://example.com/apps.json"))
                    .font(Mono.font(.body))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(check)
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
                    Text("Links from AltStore, SideStore and Feather work too.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Continue", enabled: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: check)
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
        }
        .onChange(of: text) { _, _ in problem = nil }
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
        withAnimation(Theme.smooth) { stage = .checking }
        Task {
            let result = await model.catalogue.checkSource(link)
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
                        let title = model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName))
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
            PrimaryButton(title: "Add Source") { add(candidate) }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
        }
    }

    /// Adds it and lands on Discover's Sources side, where the new shelf is on top: that teaches where sources
    /// live the moment it matters.
    private func add(_ candidate: SourceCandidate) {
        model.catalogue.addSource(candidate)
        SourceClipboard.shared.settle()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
        model.tab = .browse
        model.browsePath = NavigationPath()
        side = .sources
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
