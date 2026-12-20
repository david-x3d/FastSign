import SwiftUI

/// Candidate design for the space under the build card (`-FSInfoDesign 2`): a short stack of companion cards.
/// The extras lead in a tinted card that echoes the build card, the tweaks sit in a plain card and About sinks into
/// a quiet one, so a heavy build reads top down in order of what changes the decision.
struct BuildInfoTwo: View {
    let info: BuildInfo
    let tint: Color
    /// Opens a tweak's detail sheet.
    let open: (TweakInfo) -> Void

    /// The dock leaves the pre-flight warning out when this design shows it itself.
    static let showsAttention = true

    @Environment(\.tintedCard) private var card
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false

    private let corner: CGFloat = 18
    private let inset = ConfigurePrint.inset
    private let tweakLimit = 4

    private var hasExtras: Bool { info.tweaks.premium || info.tweaks.blocksAds || info.tweaks.uploaderPopup }
    private var hasAnything: Bool {
        hasExtras || !info.tweaks.shown.isEmpty || info.tweaks.fixes > 0 || !info.attention.isEmpty || !info.about.isEmpty
    }

    var body: some View {
        if hasAnything {
            VStack(alignment: .leading, spacing: 12) {
                if !info.attention.isEmpty { attentionCard }
                if hasExtras { extrasCard }
                if !info.tweaks.shown.isEmpty { tweaksCard }
                if info.tweaks.fixes > 0 { fixesLine }
                if !info.about.isEmpty { aboutCard }
            }
            .onChange(of: info.tweaks) { _, _ in expanded = false }
        }
    }

    // MARK: Pre-flight

    private var attentionCard: some View {
        InfoSurface(corner: corner) {
            VStack(spacing: 0) {
                ForEach(Array(info.attention.enumerated()), id: \.element.id) { i, check in
                    HStack(alignment: .top, spacing: 12) {
                        glyph(symbol(for: check.level), colour: colour(for: check.level))
                        Text(check.detail ?? "\(check.label): \(check.value)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, 13)
                    if i < info.attention.count - 1 { hairline }
                }
            }
        }
    }

    private func symbol(for level: PreflightCheck.Level) -> String {
        switch level {
        case .blocker: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        default: return "info.circle.fill"
        }
    }

    private func colour(for level: PreflightCheck.Level) -> Color {
        switch level {
        case .blocker: return Theme.failure
        case .warning: return Theme.caution
        default: return card.ink(tint)
        }
    }

    // MARK: Extras

    private var extras: [(title: String, symbol: String, colour: Color)] {
        var items: [(title: String, symbol: String, colour: Color)] = []
        if info.tweaks.premium { items.append(("Premium unlocked", "lock.open", card.ink(tint))) }
        if info.tweaks.blocksAds { items.append(("Blocks ads", "nosign", card.ink(tint))) }
        if info.tweaks.uploaderPopup { items.append(("Shows a popup from the uploader", "megaphone", Theme.caution)) }
        return items
    }

    private var extrasCard: some View {
        let items = extras
        return InfoSurface(fill: card.base, wash: tint, corner: corner) {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        HStack(spacing: 12) {
                            glyph(item.symbol, colour: item.colour)
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, inset)
                        .padding(.vertical, 13)
                        .accessibilityElement(children: .combine)
                        if i < items.count - 1 { hairline }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        VStack(spacing: 8) {
                            glyph(item.symbol, colour: item.colour)
                            Text(item.title)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary.opacity(0.92))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 6)
                        .overlay(alignment: .leading) {
                            if i > 0 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.1))
                                    .frame(width: 0.5)
                                    .padding(.vertical, 14)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: Tweaks

    private var tweaksCard: some View {
        let all = info.tweaks.shown
        let visible = expanded ? all : Array(all.prefix(tweakLimit))
        return InfoSurface(corner: corner) {
            VStack(spacing: 0) {
                Text(all.count == 1 ? "Includes 1 tweak" : "Includes \(all.count) tweaks")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inset)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                hairline
                ForEach(Array(visible.enumerated()), id: \.element.id) { i, tweak in
                    if tweak.hasDetail {
                        Button { open(tweak) } label: { tweakRow(tweak) }
                            .buttonStyle(.plain)
                    } else {
                        tweakRow(tweak)
                    }
                    if i < visible.count - 1 { hairline }
                }
                if all.count > tweakLimit {
                    hairline
                    Button {
                        withAnimation(Theme.smooth) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(expanded ? "Show fewer" : "Show all \(all.count)")
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func tweakRow(_ tweak: TweakInfo) -> some View {
        let hint = tweak.summary.isEmpty ? tweak.features.first : tweak.summary
        return HStack(spacing: 12) {
            TweakGlyph(symbol: tweak.symbol, size: 36, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                if let hint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if tweak.hasDetail {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: Fixes

    private var fixesLine: some View {
        HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver").font(.footnote.weight(.medium))
            Text(info.tweaks.fixes == 1 ? "Plus 1 sideloading fix." : "Plus \(info.tweaks.fixes) sideloading fixes.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, inset)
        .padding(.top, 2)
    }

    // MARK: About

    private var aboutCard: some View {
        let about = info.about.about.flatMap { $0.isEmpty ? nil : $0 }
        let source = info.about.aboutSource.flatMap { $0.isEmpty ? nil : $0 }
        let note = info.about.note.flatMap { $0.isEmpty ? nil : $0 }
        return InfoSurface(fill: Theme.quietCard, corner: corner) {
            VStack(alignment: .leading, spacing: 0) {
                if let about {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("About")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if let source {
                            Text(source)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, inset)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                    ClampedParagraph(text: about, lines: 4)
                        .padding(.horizontal, inset)
                        .padding(.bottom, note == nil ? 16 : 14)
                    if note != nil { hairline }
                }
                if let note {
                    Text("This build")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, inset)
                        .padding(.top, 14)
                        .padding(.bottom, 8)
                    ClampedParagraph(text: note, lines: 6)
                        .padding(.horizontal, inset)
                        .padding(.bottom, 16)
                }
            }
        }
    }

    // MARK: Pieces

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 0.5)
            .padding(.horizontal, inset)
    }

    private func glyph(_ symbol: String, colour: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(colour)
            .frame(width: 32, height: 32)
            .background(colour.opacity(card.wash(0.15)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A companion card below the build card: same corner as the build card, with an optional tint wash pulled from
/// the top right so the two cards feel cut from the same material.
private struct InfoSurface<Content: View>: View {
    var fill: Color = Theme.card
    var wash: Color? = nil
    let corner: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.tintedCard) private var card

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content()
            .background {
                ZStack {
                    fill
                    if let wash {
                        LinearGradient(colors: [wash.opacity(card.wash(0.26)), wash.opacity(card.wash(0.04))],
                                       startPoint: .topTrailing, endPoint: .bottomLeading)
                    }
                }
                .clipShape(shape)
            }
            .tintedCardEdge(shape)
    }
}

/// About text clamped with a More that opens it in place, matching the app page's existing about block.
private struct ClampedParagraph: View {
    let text: String
    var lines = 4
    @State private var open = false
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.body)
                .lineLimit(open ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                // The whole text, measured unseen: More shows only when the clamp hides something.
                .background(alignment: .top) {
                    Text(text).font(.body).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                }
            if !open && full > shown + 1 {
                Button("More") { withAnimation(Theme.smooth) { open = true } }
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
