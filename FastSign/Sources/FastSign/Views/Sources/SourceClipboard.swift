import SwiftUI
import UIKit

/// Notices a web link on the clipboard without reading it: pattern detection never shows the paste prompt, and the
/// system PasteButton reads the link only when tapped. The card is offered once per copy, for one visit, and not for
/// a copy that was dismissed, pasted, or that a source was just added or copied from.
@MainActor
@Observable
final class SourceClipboard {
    static let shared = SourceClipboard()

    private(set) var offersLink = false
    /// The clipboard change last dismissed or used. Only a higher number is a new copy: iOS starts counting again now
    /// and then, without a restart and with the same copy still there, so a lower one says nothing new.
    /// The first launch settles whatever is already there: it predates FastSign (often the link FastSign itself was
    /// installed from), and pattern detection can't tell an old copy from a new one.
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

    /// The current copy has been dealt with: dismissed, pasted, added, or is a link FastSign put there itself.
    func settle() {
        settled = UIPasteboard.general.changeCount
        UserDefaults.standard.set(settled, forKey: "clipboard.settled")
        show(false)
    }

    /// FastSign went to the background: a card nobody used isn't offered again for the same copy.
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

/// One quiet card with the system Paste capsule: "You copied a link" when one is on the clipboard, or on the
/// empty Sources side the way to add a first source.
struct ClipboardCard: View {
    @Environment(AppModel.self) private var model
    /// The empty Sources side: the card stays when there's no link, with the first-source line instead.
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
