import SwiftUI

/// The sections under the build card: the build's extras as one summary card, its named tweaks as tinted tiles,
/// then the about text and uploader's note in a quiet card at the bottom.
struct ConfigureInfo: View {
    let info: BuildInfo
    let tint: Color
    /// Opens a tweak's detail sheet.
    let open: (TweakInfo) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// Lines up with the build card's own text inset rather than its outer edge.
    private let inset: CGFloat = ConfigurePrint.inset
    private let gap: CGFloat = 22
    private let radius: CGFloat = 20
    /// A shared glyph column keeps the extras card's text on one line down the card.
    private let glyphColumn: CGFloat = 42
    private let rowPadding: CGFloat = 16
    private let rowGap: CGFloat = 14

    var body: some View {
        if !isEmpty {
            VStack(alignment: .leading, spacing: gap) {
                if hasExtras { extrasCard }
                if !info.tweaks.shown.isEmpty { tweakSection(info.tweaks.shown) }
                if !info.about.isEmpty { aboutCard }
            }
        }
    }

    private var isEmpty: Bool {
        info.tweaks.shown.isEmpty && !hasExtras && info.about.isEmpty
    }

    private var hasExtras: Bool {
        info.tweaks.premium || info.tweaks.blocksAds || info.tweaks.uploaderPopup || info.tweaks.fixes > 0
    }

    // MARK: Extras

    private var extrasCard: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let ads = info.tweaks.blocksAds
        let popup = info.tweaks.uploaderPopup
        let fixes = info.tweaks.fixes > 0
        return VStack(spacing: 0) {
            if info.tweaks.premium {
                extraRow(symbol: "lock.open.fill", title: "Premium unlocked", colour: tint, emphasis: true)
                if ads || popup || fixes { RowSeparator(leadingInset: dividerInset) }
            }
            if ads {
                extraRow(symbol: "nosign", title: "Blocks ads", colour: tint)
                if popup || fixes { RowSeparator(leadingInset: dividerInset) }
            }
            if popup {
                extraRow(symbol: "megaphone.fill", title: "Shows a popup from the uploader", colour: Theme.caution)
                if fixes { RowSeparator(leadingInset: dividerInset) }
            }
            if info.tweaks.fixes > 0 {
                HStack(spacing: rowGap) {
                    InfoGlyph(symbol: "wrench.adjustable.fill", size: 34, colour: tint)
                        .frame(width: glyphColumn)
                    Text(info.tweaks.fixes == 1 ? "1 sideloading fix" : "\(info.tweaks.fixes) sideloading fixes")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, rowPadding)
                .padding(.vertical, 12)
            }
        }
        .infoSurface(shape, tint: tint, strength: 0.2)
    }

    private var dividerInset: CGFloat { rowPadding + glyphColumn + rowGap }

    private func extraRow(symbol: String, title: String, colour: Color, emphasis: Bool = false) -> some View {
        HStack(spacing: rowGap) {
            InfoGlyph(symbol: symbol, size: emphasis ? 42 : 34, colour: colour)
                .frame(width: glyphColumn)
            Text(title)
                .font(emphasis ? .title3.weight(.semibold) : .body.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, rowPadding)
        .padding(.vertical, emphasis ? 16 : 13)
    }

    // MARK: Tweaks

    private func tweakSection(_ shown: [TweakInfo]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shown.count == 1 ? "Includes 1 tweak" : "Includes \(shown.count) tweaks")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, inset)
                .accessibilityAddTraits(.isHeader)
            // A lone tweak fills the row; at accessibility sizes every tweak does, so names can wrap freely.
            if shown.count == 1 || typeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    ForEach(shown) { wideTweak($0) }
                }
            } else {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 10, alignment: .topLeading),
                    GridItem(.flexible(), spacing: 10, alignment: .topLeading),
                ], spacing: 10) {
                    ForEach(shown) { tweakTile($0) }
                }
            }
        }
    }

    @ViewBuilder
    private func tweakTile(_ tweak: TweakInfo) -> some View {
        if tweak.hasDetail {
            Button { open(tweak) } label: { tweakTileBody(tweak) }
                .buttonStyle(PressScale())
        } else {
            tweakTileBody(tweak)
        }
    }

    private func tweakTileBody(_ tweak: TweakInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                TweakGlyph(symbol: tweak.symbol, size: 38, tint: tint)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if tweak.hasDetail {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tweak.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                if !tweak.summary.isEmpty {
                    Text(tweak.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.top, 12)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
        .infoSurface(shape, tint: tint, strength: 0.13)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func wideTweak(_ tweak: TweakInfo) -> some View {
        if tweak.hasDetail {
            Button { open(tweak) } label: { wideTweakBody(tweak) }
                .buttonStyle(PressScale())
        } else {
            wideTweakBody(tweak)
        }
    }

    private func wideTweakBody(_ tweak: TweakInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return HStack(spacing: rowGap) {
            TweakGlyph(symbol: tweak.symbol, size: 44, tint: tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(tweak.displayName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                if !tweak.summary.isEmpty {
                    Text(tweak.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if tweak.hasDetail {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, rowPadding)
        .padding(.vertical, 14)
        .infoSurface(shape, tint: tint, strength: 0.13)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    // MARK: About

    private var aboutCard: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let about = info.about.about.flatMap { $0.isEmpty ? nil : $0 }
        let note = info.about.note.flatMap { $0.isEmpty ? nil : $0 }
        return VStack(alignment: .leading, spacing: 0) {
            if let about {
                VStack(alignment: .leading, spacing: 8) {
                    aboutHeading(info.about.aboutSource)
                    ClampedInfoText(text: about, lines: 4)
                }
                .padding(rowPadding)
                if note != nil { RowSeparator(leadingInset: rowPadding) }
            }
            if let note {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This build")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    ClampedInfoText(text: note, lines: 5)
                }
                .padding(rowPadding)
            }
        }
        .infoSurface(shape, tint: tint, strength: 0.06)
    }

    @ViewBuilder
    private func aboutHeading(_ source: String?) -> some View {
        let title = Text("About").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
        let detail = source.flatMap { $0.isEmpty ? nil : $0 }
        if let detail, !typeSize.isAccessibilitySize {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title
                Spacer(minLength: 8)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                title
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Pieces

/// A symbol on a soft tinted tile, drawn with the card's readable ink rather than white so it holds contrast in
/// both appearances.
private struct InfoGlyph: View {
    let symbol: String
    var size: CGFloat = 34
    let colour: Color
    @Environment(\.tintedCard) private var card

    var body: some View {
        Image(systemName: UIImage(systemName: symbol) == nil ? "puzzlepiece.extension" : symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(card.ink(colour))
            .frame(width: size, height: size)
            .background(colour.opacity(card.wash(0.18)), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Clamped secondary text with a More that opens in place, measured unseen so More only shows when lines are cut.
private struct ClampedInfoText: View {
    let text: String
    var lines = 4
    @State private var open = false
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(open ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .top) {
                    Text(text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                }
            if !open && full > shown + 1 {
                Button("More") { withAnimation(Theme.smooth) { open = true } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The tinted-card family of the build card, reused for its sub-cards: base, a wash in the app's colour, and edge.
private struct InfoSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color
    let strength: Double
    @Environment(\.tintedCard) private var card

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    card.base
                    LinearGradient(colors: [tint.opacity(card.wash(strength)), tint.opacity(card.wash(strength * 0.15))],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .clipShape(shape)
            }
            .tintedCardEdge(shape)
    }
}

private extension View {
    func infoSurface(_ shape: some InsettableShape, tint: Color, strength: Double) -> some View {
        modifier(InfoSurface(shape: shape, tint: tint, strength: strength))
    }
}
