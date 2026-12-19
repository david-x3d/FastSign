import SwiftUI

/// Everything an app page concept needs, worked out once by AppPageView. Concepts draw the whole page below the
/// navigation bar (back and More stay system controls) and own their scrolling and background.
struct AppPageContext {
    /// The app: clean name, every build (newest upload first), icon.
    let group: AppGroup
    /// The build Get installs right now. Changes when `select` is called.
    let build: CatalogueBuild
    /// Every distinct build of the app, the current one included, newest first.
    let builds: [CatalogueBuild]
    let iconURL: URL?
    /// An imported IPA's own icon, when the page shows a file rather than the catalogue.
    let iconPNG: Data?
    /// The icon's dominant colour (nil until it has loaded).
    let palette: IconPalette?
    /// The App Store's (or repo's) description of the app, and the uploader's note on this build.
    let about: AppDescription
    /// App version, size, needs iOS, source.
    let facts: [FactStrip.Fact]
    /// Pre-flight warnings and blockers for this build (empty when all is fine).
    let attention: [PreflightCheck]
    let checked: Bool
    /// A blocker means Get can't work for this build.
    let blocked: Bool
    /// The page shows an IPA opened from Files, not a catalogue app.
    let imported: Bool
    /// Make another build the current one.
    let select: (CatalogueBuild) -> Void

    var appName: String { group.name }
    /// "YTKACE 1.2.2", or "YouTube 21.50.4" for a plain build.
    func title(of build: CatalogueBuild) -> String { group.buildTitle(build) }
    /// The tweak build's own name ("YTKACE 1.2.2"), nil for the plain app.
    func variant(of build: CatalogueBuild) -> String? { imported ? nil : group.variant(of: build) }
    /// The tweaks people care about in a build (most common first) and how many sideloading fixes it carries.
    func tweaks(of build: CatalogueBuild) -> BuildTweaks { BuildTweaks(build) }
    func isCurrent(_ other: CatalogueBuild) -> Bool { group.isSameBuild(other, build) }
    /// "5 days ago", "12 Nov", "Mar 2025".
    func age(of build: CatalogueBuild) -> String? { imported ? nil : Fmt.age(build.date) }
    /// The app's colour, tamed for a dark canvas.
    var tint: Color { AppPageView.tint(palette) }
}

/// Shown until a concept is built.
struct ConceptPlaceholder: View {
    let name: String
    var body: some View {
        Text("\(name) is not built yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
