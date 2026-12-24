import Foundation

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
