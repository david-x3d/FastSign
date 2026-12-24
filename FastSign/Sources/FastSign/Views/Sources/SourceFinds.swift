import SwiftUI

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
struct SourceFindsList: View {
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
struct AlreadyIncludedNote: View {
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
