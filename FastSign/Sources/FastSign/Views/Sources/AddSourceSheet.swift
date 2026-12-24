import SwiftUI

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

/// A quiet line under the list with a symbol in a fixed column, so separate notes read as separate.
struct PreviewNote: View {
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
