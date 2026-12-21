import SwiftUI

// MARK: - Tweaks of a build

/// What one build carries: the tweaks people care about (most common first), and how many sideloading fixes.
struct BuildTweaks: Hashable {
    var shown: [TweakInfo] = []
    var fixes = 0
    /// From the anonymous injected files' roles: no tweak name to show, but the user should know.
    var premium = false
    var blocksAds = false
    var uploaderPopup = false

    init(_ build: CatalogueBuild) {
        let facts = build.facts
        let resolved = TweakLibrary.resolve(tweaks: facts?.tweaks, injected: facts?.injected, tweakIds: facts?.tweakIds)
        shown = resolved.shown
        fixes = resolved.fixes
        premium = resolved.premium
        blocksAds = resolved.blocksAds
        uploaderPopup = resolved.uploaderPopup
    }

    var isEmpty: Bool { shown.isEmpty && !premium && !blocksAds && !uploaderPopup }
}

extension AppGroup {
    /// Every distinct build, the current one included, in the group's order (newest first).
    func allDistinctBuilds() -> [CatalogueBuild] { distinctBuilds(excluding: nil) }

    func isSameBuild(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Bool {
        (variant(of: a) ?? "").lowercased() == (variant(of: b) ?? "").lowercased()
    }

    func buildTitle(_ build: CatalogueBuild) -> String { variant(of: build) ?? "\(name) \(build.version)" }
}

extension CatalogueBuild {
    /// "5 days ago · TubeVault"
    var ageAndSource: String {
        let source = sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return [Fmt.age(date), source.isEmpty ? nil : source].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Small pieces

/// A tweak's symbol on a soft tile tinted with the app's colour.
struct TweakGlyph: View {
    let symbol: String
    var size: CGFloat = 36
    var tint: Color

    var body: some View {
        Image(systemName: UIImage(systemName: symbol) == nil ? "puzzlepiece.extension" : symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.opacity(0.55), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

// MARK: - Tweak detail

extension TweakInfo {
    /// The name shown in tweak tiles and the detail sheet. Raw filenames stay untouched in `name` for identity.
    var displayName: String { TweakDisplayName.display(name) }

    /// A tweak with no summary, features or link has nothing for the detail sheet to show.
    var hasDetail: Bool { !summary.isEmpty || !features.isEmpty || !link.isEmpty }
}

/// A sheet whose height fits its content, scrolling only once the content passes most of the screen.
struct TweakDetailSheet: View {
    let tweak: TweakInfo
    var tint: Color
    @ViewState private var contentHeight: CGFloat = 0

    private let margin: CGFloat = 24
    private let top: CGFloat = 30
    /// Smaller than the top: the sheet adds the home indicator inset below the content.
    private let bottom: CGFloat = 12
    private let gap: CGFloat = 18
    private let rowHeight: CGFloat = 52
    private let maxHeightFraction: CGFloat = 0.85
    private let unmeasuredHeight: CGFloat = 360

    var body: some View {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }.first ?? 900
        let tall = contentHeight > screen * maxHeightFraction
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    TweakGlyph(symbol: tweak.symbol, size: 52, tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tweak.displayName).font(.title3.bold())
                        if !tweak.author.isEmpty {
                            Text("by \(tweak.author)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if !tweak.summary.isEmpty {
                    Text(tweak.summary).font(.body).padding(.top, gap)
                }
                if !tweak.features.isEmpty {
                    FeatureRowsCard(features: tweak.features, tint: tint)
                        .padding(.top, gap)
                }
                if let url = URL(string: tweak.link), !tweak.link.isEmpty {
                    Link(destination: url) {
                        HStack(spacing: 8) {
                            Text("Project page").foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(url.host() ?? "").foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: rowHeight)
                        .cardBackground(Theme.sheetCard)
                    }
                    .padding(.top, gap)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .presentationDetents([tall ? .large : .height(contentHeight > 0 ? contentHeight : unmeasuredHeight)])
        .presentationBackground(Theme.sheet)
    }
}

/// Features in a card: a small tinted tick per row, with hairlines inset to the text.
private struct FeatureRowsCard: View {
    let features: [String]
    var tint: Color
    @Environment(\.tintedCard) private var card

    private let inset: CGFloat = 16
    private let vertical: CGFloat = 13
    private let checkWidth: CGFloat = 14
    private let checkGap: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                HStack(alignment: .firstTextBaseline, spacing: checkGap) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(card.ink(tint))
                        .frame(width: checkWidth, alignment: .leading)
                    Text(feature).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, inset)
                .padding(.vertical, vertical)
                if index < features.count - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 0.5)
                        .padding(.leading, inset + checkWidth + checkGap)
                }
            }
        }
        .cardBackground(Theme.sheetCard)
    }
}
