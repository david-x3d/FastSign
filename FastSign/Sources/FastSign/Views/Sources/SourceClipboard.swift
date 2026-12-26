import SwiftUI
import UIKit

/// Notices when you've copied a link, without reading it. iOS can tell us there's a link without asking you. We only
/// see it once you tap Paste. Each copy gets offered once.
@MainActor
@Observable
final class SourceClipboard {
    static let shared = SourceClipboard()

    private(set) var offersLink = false
    /// The last copy we've dealt with. Only a higher number is a new one. iOS starts over now and then, so a lower one
    /// doesn't mean anything. Whatever's there the first time doesn't count, it's probably the link you got FastSign
    /// from.
    @ObservationIgnored private var settled: Int = {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "clipboard.settled") == nil {
            defaults.set(UIPasteboard.general.changeCount, forKey: "clipboard.settled")
        }
        return defaults.integer(forKey: "clipboard.settled")
    }()
    #if DEBUG
    /// A lens holds the card up whatever the clipboard says.
    @ObservationIgnored var pinned = false
    #endif

    func check() async {
        #if DEBUG
        if pinned { return }
        #endif
        let board = UIPasteboard.general
        let count = board.changeCount
        if count < settled { settle() }
        guard count > settled, board.hasURLs || board.hasStrings else { return show(false) }
        let found = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            // @Sendable: UIKit answers on its own queue, so the closure mustn't inherit the main actor.
            board.detectPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL]) { @Sendable result in
                done.resume(returning: (try? result.get())?.contains(\UIPasteboard.DetectedValues.probableWebURL) ?? false)
            }
        }
        // Changed while it looked: the next check sees the new copy.
        guard board.changeCount == count else { return }
        show(found)
    }

    /// Done with this one: added, dismissed, or we copied it ourselves.
    func settle() {
        settled = UIPasteboard.general.changeCount
        UserDefaults.standard.set(settled, forKey: "clipboard.settled")
        show(false)
    }

    /// You left without using it, so don't offer it again.
    func leave() {
        #if DEBUG
        if pinned { return }
        #endif
        if offersLink { settle() }
    }

    #if DEBUG
    func pin() {
        pinned = true
        show(true)
    }
    #endif

    private func show(_ on: Bool) {
        guard offersLink != on else { return }
        withAnimation(Theme.smooth) { offersLink = on }
    }
}

/// "You copied a link", with a Paste button. If you don't have any sources yet, it tells you how to add one.
struct ClipboardCard: View {
    @Environment(AppModel.self) private var model
    /// No sources yet, so show it even without a link.
    var emptyState = false

    var body: some View {
        let copied = SourceClipboard.shared.offersLink
        HStack(spacing: 12) {
            if copied {
                Image(systemName: "link")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if copied {
                    Text("You copied a link").font(.body)
                    Text("Add it as a source").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Paste a link someone shared and its apps appear here and in Search.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { @MainActor in paste(text) }
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(Theme.lime)
            .foregroundStyle(Color.black)
            if copied {
                Button { SourceClipboard.shared.settle() } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, Theme.margin)
        .padding(.trailing, copied ? 8 : Theme.margin)
        .padding(.vertical, 12)
        .frame(minHeight: 72)
        .cardBackground(Theme.quietCard)
    }

    private func paste(_ text: String) {
        SourceClipboard.shared.settle()
        model.sourceLink = SourceLinkRequest(text: text)
    }
}
