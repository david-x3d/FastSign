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
        let c = model.catalogue
        List {
            Section {
                SourceRowLabel(name: FastSignFeeds.sourceName, iconURL: nil, count: c.fastSignAppCount,
                               detail: "built in", problem: nil, refreshing: false)
            }
            Section {
                if c.sources.isEmpty {
                    Text("Add any AltStore source and its apps join Discover and Search.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                }
                ForEach(c.sources) { s in
                    NavigationLink(value: SourceRoute(id: s.id)) {
                        SourceRowLabel(source: s, refreshing: c.refreshingSources.contains(s.id))
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { withAnimation { c.removeSource(s) } }
                    }
                    .contextMenu {
                        Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = s.url }
                        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { c.removeSource(s) } }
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
        .refreshable { await c.refreshSources(force: true) }
        .animation(Theme.smooth, value: c.sources)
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

    init(name: String, iconURL: URL?, count: Int, detail: String, problem: String?, refreshing: Bool) {
        self.name = name
        self.iconURL = iconURL
        self.count = count
        self.detail = detail
        self.problem = problem
        self.refreshing = refreshing
    }

    init(source s: SourceRecord, refreshing: Bool) {
        self.init(name: s.name, iconURL: s.iconURL, count: s.appCount,
                  detail: s.refreshedAt.map { "checked " + SourceDates.short($0) } ?? "not checked yet",
                  problem: s.problem, refreshing: refreshing)
    }

    var body: some View {
        HStack(spacing: 12) {
            SourceIcon(url: iconURL, name: name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body).lineLimit(1)
                if let problem {
                    Text(problem).font(.subheadline).foregroundStyle(Theme.failure).lineLimit(2)
                } else {
                    (Text("\(count)").font(Mono.font(.subheadline)) + Text(count == 1 ? " app, " : " apps, ") + Text(detail))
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
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM"
        return f.string(from: date)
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
        let c = model.catalogue
        Group {
            if let source = c.sources.first(where: { $0.id == sourceID }) {
                content(source)
            } else {
                EmptyState(title: "Source removed").frame(maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ s: SourceRecord) -> some View {
        let c = model.catalogue
        let apps = c.sourceApps(s.id)
        let skipped = c.sourceSkipped[s.id] ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(s)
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
        .refreshable { await c.refreshSources(force: true, only: [s.id]) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(s.name).font(.headline).lineLimit(1)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = s.url }
                    Button("Remove Source", systemImage: "trash", role: .destructive) { confirmRemove = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove \(s.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Source", role: .destructive) {
                dismiss()
                c.removeSource(s)
            }
        } message: {
            Text("Its apps leave Discover and Search. Apps you've installed stay.")
        }
    }

    private func header(_ s: SourceRecord) -> some View {
        HStack(alignment: .center, spacing: 16) {
            SourceIcon(url: s.iconURL, name: s.name, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.name)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(s.url.host() ?? s.url.absoluteString)
                    .font(Mono.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let problem = s.problem {
                    Text(problem + " Showing the last copy.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.failure)
                } else if let at = s.refreshedAt {
                    (Text("\(s.appCount)").font(Mono.font(.subheadline)) + Text(s.appCount == 1 ? " app, checked " : " apps, checked ")
                        + Text(SourceDates.short(at)).font(Mono.font(.subheadline)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// The newest build on the app's line from any source, as every list does (AppGroup.freshest(like:)).
    private func row(_ upload: CatalogueBuild, last: Bool) -> some View {
        let c = model.catalogue
        let build = c.current(upload)
        return NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
            AppRow(iconURL: c.iconURL(for: build),
                   title: c.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                   subtitle: SourceText.subtitle(build, in: c, showSource: build.sourceID != upload.sourceID),
                   showsSeparator: !last) {
                RowGetButton(build: build)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Row subtitles for source builds: "1.10.0 · Nightfall Repo".
enum SourceText {
    @MainActor
    static func subtitle(_ build: CatalogueBuild, in c: CatalogueStore, showSource: Bool) -> String {
        let base = c.variant(of: build) ?? build.version
        guard showSource, !build.sourceName.isEmpty else { return base }
        let source = build.sourceID != nil ? build.sourceName : FastSignFeeds.sourceName
        return base.isEmpty ? source : base + " \u{00B7} " + source
    }
}

// MARK: - Browse: From your sources

/// The newest apps across the user's sources, under Latest. Only when there are sources.
struct FromYourSources: View {
    @Environment(AppModel.self) private var model
    let margin: CGFloat

    var body: some View {
        let c = model.catalogue
        let items = c.newestFromSources(limit: 5)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink(value: ListRoute.sources) { SectionHeader(title: "From your sources", chevron: true) }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, upload in
                        let build = c.current(upload)
                        NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
                            AppRow(iconURL: c.iconURL(for: build),
                                   title: c.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                                   subtitle: SourceText.subtitle(build, in: c, showSource: true),
                                   showsSeparator: i < items.count - 1) {
                                Image(systemName: "chevron.forward")
                                    .font(.system(.footnote, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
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
                case .ready(let c): ready(c)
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
        if let c = request?.candidate {
            text = c.url.absoluteString
            stage = .ready(c)
            detent = .large
        } else if let t = request?.text, !t.isEmpty {
            text = t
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
                        guard let s = strings.first else { return }
                        Task { @MainActor in
                            text = s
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
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if case .checking = stage { return }
        problem = nil
        focused = false
        withAnimation(Theme.smooth) { stage = .checking }
        Task {
            let result = await model.catalogue.checkSource(t)
            withAnimation(Theme.smooth) {
                switch result {
                case .success(let c):
                    stage = .ready(c)
                    detent = .large
                case .failure(let p):
                    problem = p
                    stage = .entering
                }
            }
        }
    }

    // MARK: Ready

    private func ready(_ c: SourceCandidate) -> some View {
        let p = c.parsed
        let shown = Array(p.rows.prefix(5))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    SourceIcon(url: p.iconURL, name: p.name, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.name).font(.title2.bold()).lineLimit(2)
                        Text(c.url.host() ?? c.url.absoluteString)
                            .font(Mono.font(.subheadline))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        (Text("\(p.appCount)").font(Mono.font(.subheadline)) + Text(p.appCount == 1 ? " app" : " apps"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .padding(.bottom, Theme.groupGap)

                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                        // Clean names as rows show them ("Stremio-2.0.7" -> Stremio), the tweak or version on the right.
                        let title = model.catalogue.displayName(for: b.bundleID, fallback: NameCleaner.base(b.rawName))
                        HStack(spacing: 12) {
                            AppIcon(url: b.iconURL, size: 40)
                            Text(title).font(.body).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(NameCleaner.variant(b, groupName: title) ?? b.version)
                                .font(Mono.font(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(minHeight: 56)
                        .overlay(alignment: .bottom) {
                            if i < shown.count - 1 { Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if p.appCount > shown.count {
                    (Text("and ") + Text("\(p.appCount - shown.count)").font(Mono.font(.footnote)) + Text(" more"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                if !p.skipped.isEmpty {
                    Text(p.skipped.count == 1 ? "1 app in it couldn't be read and will be left out."
                                              : "\(p.skipped.count) apps in it couldn't be read and will be left out.")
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
                model.catalogue.addSource(c)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, 8)
        }
    }
}
