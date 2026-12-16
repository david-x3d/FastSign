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

// MARK: - Sources

/// Every source FastSign reads: its own catalogue first, then the user's AltStore sources.
struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        let catalogue = model.catalogue
        List {
            Section {
                SourceRowLabel(name: FastSignFeeds.sourceName, iconURL: nil, count: catalogue.fastSignAppCount,
                               detail: "built in", problem: nil, refreshing: false)
            }
            Section {
                if catalogue.sources.isEmpty {
                    Text("Add any AltStore source and its apps join Discover and Search.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                }
                ForEach(catalogue.sources) { source in
                    NavigationLink(value: SourceRoute(id: source.id)) {
                        SourceRowLabel(source: source, refreshing: catalogue.refreshingSources.contains(source.id))
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { withAnimation { catalogue.removeSource(source) } }
                    }
                    .contextMenu {
                        Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = source.url }
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            withAnimation { catalogue.removeSource(source) }
                        }
                    }
                }
                Button { adding = true } label: {
                    Label("Add Source", systemImage: "plus")
                        .frame(minHeight: 44)
                }
                .foregroundStyle(.primary)
            }
        }
        .listSectionSpacing(Theme.groupGap)
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add Source")
            }
        }
        .sheet(isPresented: $adding) { AddSourceSheet().padSheet() }
        .refreshable { await catalogue.refreshSources(force: true) }
        .animation(Theme.smooth, value: catalogue.sources)
    }
}

/// Icon, name, and one line: "12 apps, checked 14:05", or what went wrong.
struct SourceRowLabel: View {
    let name: String
    let iconURL: URL?
    let count: Int
    let detail: String
    let problem: String?
    let refreshing: Bool

    var body: some View {
        HStack(spacing: 12) {
            SourceIcon(url: iconURL, name: name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body).lineLimit(1)
                if let problem {
                    Text(problem).font(.subheadline).foregroundStyle(Theme.failure).lineLimit(2)
                } else {
                    (SourceText.appCount(count) + Text(", ") + Text(detail))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if refreshing { ProgressView().accessibilityLabel("Checking") }
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

extension SourceRowLabel {
    init(source: SourceRecord, refreshing: Bool) {
        self.init(name: source.name, iconURL: source.iconURL, count: source.appCount,
                  detail: source.refreshedAt.map { "checked " + SourceDates.short($0) } ?? "not checked yet",
                  problem: source.problem, refreshing: refreshing)
    }
}

/// A source's icon, or its first letter on a quiet squircle when it has none.
struct SourceIcon: View {
    let url: URL?
    let name: String
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            AppIcon(url: url, size: size)
            if url == nil {
                Text(String(name.first.map { String($0).uppercased() } ?? "?"))
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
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
}

// MARK: - One source

struct SourceAppsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.dismiss) private var dismiss
    let sourceID: String
    @State private var confirmRemove = false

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
        let apps = catalogue.sourceApps(source.id)
        let skipped = catalogue.sourceSkipped[source.id] ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(source)
                    .padding(.horizontal, layout.margin)
                    .padding(.top, 8)
                    .padding(.bottom, Theme.groupGap)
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
                    .padding(.horizontal, layout.margin)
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
        .refreshable { await catalogue.refreshSources(force: true, only: [source.id]) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(source.name).font(.headline).lineLimit(1)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = source.url }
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

    private func header(_ source: SourceRecord) -> some View {
        SourceHeader(name: source.name, iconURL: source.iconURL, url: source.url, nameIsHeading: true) {
            if let problem = source.problem {
                Text(problem + " Showing the last copy.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.failure)
            } else if let checked = source.refreshedAt {
                (SourceText.appCount(source.appCount) + Text(", checked ")
                    + Text(SourceDates.short(checked)).font(Mono.font(.subheadline)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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

/// A source's icon, name and host, with whatever line the page adds under them.
private struct SourceHeader<Detail: View>: View {
    let name: String
    let iconURL: URL?
    let url: URL
    var nameIsHeading = false
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            SourceIcon(url: iconURL, name: name, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .accessibilityAddTraits(nameIsHeading ? .isHeader : [])
                Text(url.host() ?? url.absoluteString)
                    .font(Mono.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail()
            }
            Spacer(minLength: 0)
        }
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

    /// "12 apps", the number in Mono.
    static func appCount(_ count: Int, style: Font.TextStyle = .subheadline) -> Text {
        Text("\(count)").font(Mono.font(style)) + Text(count == 1 ? " app" : " apps")
    }
}

// MARK: - Discover: From your sources

/// The newest apps across the user's sources, under Latest. Only when there are sources.
struct FromYourSources: View {
    @Environment(AppModel.self) private var model
    let margin: CGFloat

    var body: some View {
        let catalogue = model.catalogue
        let items = catalogue.newestFromSources(limit: 5)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink(value: ListRoute.sources) { SectionHeader(title: "From your sources", chevron: true) }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, upload in
                        let build = catalogue.current(upload)
                        BuildRow(build: build, subtitle: SourceText.subtitle(build, in: catalogue, showSource: true),
                                 showsSeparator: i < items.count - 1) {
                            RowChevron()
                        }
                    }
                }
                .padding(.horizontal, margin)
            }
            .padding(.top, Theme.groupGap)
        }
    }
}

// MARK: - Add Source

/// Paste or type a link, FastSign checks it, then shows what it found before anything is added.
struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: SourceLinkRequest? = nil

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

    private func ready(_ candidate: SourceCandidate) -> some View {
        let parsed = candidate.parsed
        let shown = Array(parsed.rows.prefix(5))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceHeader(name: parsed.name, iconURL: parsed.iconURL, url: candidate.url) {
                    SourceText.appCount(parsed.appCount)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, Theme.groupGap)

                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, build in
                        // Clean names as rows show them ("Stremio-2.0.7" -> Stremio), the tweak or version on the right.
                        let title = model.catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName))
                        HStack(spacing: 12) {
                            AppIcon(url: build.iconURL, size: 40)
                            Text(title).font(.body).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(NameCleaner.variant(build, groupName: title) ?? build.version)
                                .font(Mono.font(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(minHeight: 56)
                        .overlay(alignment: .bottom) {
                            if i < shown.count - 1 { RowSeparator() }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if parsed.appCount > shown.count {
                    (Text("and ") + Text("\(parsed.appCount - shown.count)").font(Mono.font(.footnote)) + Text(" more"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                if !parsed.skipped.isEmpty {
                    Text(parsed.skipped.count == 1 ? "1 app in it couldn't be read and will be left out."
                                                   : "\(parsed.skipped.count) apps in it couldn't be read and will be left out.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                }
                Text("Its apps join Discover and Search, marked with the source's name. Only add sources you trust.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 16)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Add Source") {
                model.catalogue.addSource(candidate)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, 8)
        }
    }
}
