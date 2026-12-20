import SwiftUI

/// Benefits sit on the canvas. The quieter card below is for the individual tweaks behind the build.
struct BuildInfoOne: View {
    let info: BuildInfo
    let tint: Color
    let open: (TweakInfo) -> Void

    static let showsAttention = false

    @Environment(\.tintedCard) private var card
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.pageLayout) private var layout
    @ScaledMetric(relativeTo: .headline) private var symbolWidth: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var symbolHeight: CGFloat = 34

    private var tweaks: BuildTweaks { info.tweaks }
    private let rowPadding: CGFloat = 14

    var body: some View {
        VStack(spacing: Theme.margin) {
            if tweaks.premium || tweaks.blocksAds || tweaks.uploaderPopup {
                highlights
            }
            if !tweaks.shown.isEmpty || tweaks.fixes > 0 {
                contents
            }
            if !info.about.isEmpty {
                // AppDescriptionView supplies its own page margins. Line its headings up with the card edges.
                AppDescriptionView(description: info.about)
                    .padding(.horizontal, -layout.margin)
                    .padding(.top, tweaks.isEmpty && tweaks.fixes == 0 ? 0 : Theme.margin)
                    .id(info.about.note)
            }
        }
    }

    private var highlights: some View {
        VStack(spacing: Theme.margin) {
            let premium = benefit("Premium unlocked", symbol: "lock.open.fill")
            let ads = benefit("Blocks ads", symbol: "hand.raised.fill")
            if tweaks.premium && tweaks.blocksAds && typeSize <= .xLarge {
                HStack(alignment: .top, spacing: 0) {
                    premium
                    Divider().padding(.vertical, 6)
                    ads
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                if tweaks.premium { premium }
                if tweaks.blocksAds { ads }
            }
            if tweaks.uploaderPopup {
                Label("Shows a popup from the uploader", systemImage: "macwindow")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, ConfigurePrint.inset)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func benefit(_ title: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title.weight(.medium))
                .foregroundStyle(card.ink(tint).gradient)
                .frame(height: symbolHeight)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tweaks.shown) { tweak in
                if tweak.id != tweaks.shown.first?.id { RowSeparator() }
                if tweak.hasDetail {
                    Button { open(tweak) } label: { entry(tweak) }
                        .buttonStyle(PressScale())
                } else {
                    entry(tweak)
                }
            }
            if tweaks.fixes > 0 {
                if !tweaks.shown.isEmpty { RowSeparator() }
                Text(tweaks.fixes == 1 ? "1 sideloading fix" : "\(tweaks.fixes) sideloading fixes")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, rowPadding)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ConfigurePrint.inset)
        .cardBackground(Theme.quietCard)
    }

    private func entry(_ tweak: TweakInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: tweak.symbol)
                        .foregroundStyle(card.ink(tint))
                        .frame(width: symbolWidth)
                        .accessibilityHidden(true)
                }
                Text(tweak.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if tweak.hasDetail {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .font(.headline)
            // Give the top-ranked tweak room to explain itself, even on a build with many smaller additions.
            if tweak.id == tweaks.shown.first?.id,
               let preview = tweak.summary.isEmpty ? tweak.features.first : tweak.summary {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, rowPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
