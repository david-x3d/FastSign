import SwiftUI

/// TestFlight-style app page: icon-tinted hero, one Get, fact strip, pre-flight table, other builds.
struct AppPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    let route: AppRoute

    @State private var selectedID: String?
    @State private var checks: [PreflightCheck] = []
    @State private var checked = false
    @State private var showAllBuilds = false
    @State private var showTitle = false

    private var group: AppGroup? { model.catalogue.group(for: route.groupKey) }

    /// A build picked under Other builds is installed exactly. A build the route names (a trending row, a pick,
    /// Latest, a link) moves to the newest on its line, so a fresh Get is never a version behind the update check.
    private var build: CatalogueBuild? {
        guard let group else { return nil }
        if let selectedID, let picked = group.builds.first(where: { $0.id == selectedID }) { return picked }
        if let wanted = route.buildID, let named = group.builds.first(where: { $0.id == wanted }) {
            return group.freshest(like: named)
        }
        return group.rowBuild
    }

    var body: some View {
        Group {
            if let group, let build {
                page(group: group, build: build)
            } else if model.catalogue.groupsComplete {
                // groupsComplete, not fullyLoaded: the builds arrive a moment before they're grouped, and in that
                // gap every app page briefly said it wasn't in your sources.
                EmptyState(title: "Not in your sources")
                    .frame(maxHeight: .infinity)
            } else {
                heroSkeleton
            }
        }
        .background {
            PaletteReader(url: group?.iconURL ?? build?.iconURL) { palette in
                IconGlow(palette: palette)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The name joins the bar once the hero has scrolled away (iOS 18+).
            ToolbarItem(placement: .principal) {
                if let group {
                    HStack(spacing: 8) {
                        AppIcon(url: group.iconURL ?? build?.iconURL, size: 24)
                        Text(group.name).font(.headline).lineLimit(1)
                    }
                    .opacity(showTitle ? 1 : 0)
                    .accessibilityHidden(!showTitle)
                }
            }
            if let url = build?.appURL {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                }
            }
        }
    }

    private func page(group: AppGroup, build: CatalogueBuild) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                let pick: (CatalogueBuild) -> Void = { picked in
                    withAnimation(Theme.smooth) {
                        selectedID = picked.id
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
                Group {
                    if layout.columns {
                        columns(group: group, build: build, pick: pick)
                    } else {
                        VStack(spacing: 0) {
                            lead(group: group, build: build, preflightHere: true, margin: layout.margin)
                            let others = group.distinctBuilds(excluding: build)
                            if !others.isEmpty {
                                otherBuilds(others, group: group, margin: layout.margin, select: pick)
                                    .padding(.top, Theme.groupGap)
                            }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .modifier(TitleOnScroll(show: $showTitle, threshold: 200))
        }
        .task(id: "\(build.id)|\(model.activeCertificate?.id ?? "-")") {
            checked = false
            // Feed facts (encryption, extensions, tweaks) let the checks run before anything downloads.
            let result = await model.engine.preflight(build.inspection, sizeBytes: build.size, minimumOS: build.minOS,
                                                      bundleID: build.bundleID)
            withAnimation(Theme.smooth) {
                checks = result
                checked = true
            }
        }
    }

    /// The page's lead: hero, Get, (pre-flight,) facts. One column on the phone. In the iPad's two columns it is the
    /// left column on its own, so a later in-place Customise can morph this
    /// column without touching the details beside it.
    @ViewBuilder private func lead(group: AppGroup, build: CatalogueBuild, preflightHere: Bool, margin: CGFloat) -> some View {
        hero(group: group, build: build, margin: margin)
            .id("top")
        PrimaryGetButton(build: build, blocked: checks.worst == .blocker)
            .padding(.horizontal, margin + 8)
            .padding(.top, 20)

        if preflightHere {
            preflight
                .padding(.horizontal, margin + 8)
                .padding(.top, 12)
        }

        FactStrip(facts: facts(build, group: group))
            .padding(.horizontal, margin)
            .padding(.top, 24)
    }

    /// iPad, wide: hero and Get on the left (400), the details on the right, 48 apart (round 2, decision 2;
    private func columns(group: AppGroup, build: CatalogueBuild, pick: @escaping (CatalogueBuild) -> Void) -> some View {
        let inColumn = PageLayout(margin: 0, width: layout.width, regular: true)
        let others = group.distinctBuilds(excluding: build)
        return HStack(alignment: .top, spacing: PageLayout.panelGap) {
            VStack(spacing: 0) {
                lead(group: group, build: build, preflightHere: false, margin: 0)
            }
            .frame(width: PageLayout.leadColumn)

            VStack(alignment: .leading, spacing: Theme.groupGap) {
                preflight
                if !others.isEmpty {
                    otherBuilds(others, group: group, margin: 0, select: pick)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Level with the hero's icon, under the bar.
            .padding(.top, 8)
        }
        .environment(\.pageLayout, inColumn)
        .padding(.horizontal, layout.margin)
    }

    // MARK: Hero

    private func hero(group: AppGroup, build: CatalogueBuild, margin: CGFloat) -> some View {
        VStack(spacing: 6) {
            AppIcon(url: group.iconURL ?? build.iconURL, size: 112)
                .padding(.bottom, 10)
            Text(group.name)
                .font(.title.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            subtitle(build: build, groupName: group.name)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, margin)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .contentTransition(.opacity)
    }

    @ViewBuilder private func subtitle(build: CatalogueBuild, groupName: String) -> some View {
        // Just the build. "Best Pick" already said itself on Browse.
        if let variant = model.catalogue.variant(of: build) {
            Text(variant)
        }
    }

    private func facts(_ b: CatalogueBuild, group: AppGroup) -> [FactStrip.Fact] {
        var f: [FactStrip.Fact] = []
        // Under "YTKACE 1.2.2" a bare "Version" would read as the tweak's: name the app it belongs to.
        let versionLabel = model.catalogue.variant(of: b) == nil ? "Version" : group.name
        if !b.version.isEmpty { f.append(.init(label: versionLabel, value: b.version)) }
        if let s = b.size, s > 0 { f.append(.init(label: "Size", value: Fmt.size(s))) }
        if let m = b.minOS, !m.isEmpty { f.append(.init(label: "Needs iOS", value: m)) }
        // Aggregated repos list every uploader ("AppDB / DPixel / ..."): the first one is enough here.
        let source = b.sourceName.components(separatedBy: " / ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        if !source.isEmpty { f.append(.init(label: "Source", value: source, mono: false)) }
        return f
    }

    // MARK: Pre-flight (Instrument table)

    /// Checks that need the user: warnings and blockers only. Everything fine collapses to one line.
    private var attention: [PreflightCheck] {
        checks.filter { $0.level == .warning || $0.level == .blocker }
    }

    @ViewBuilder private var preflight: some View {
        Group {
            if checked, !attention.isEmpty {
                PreflightTable(checks: attention)
                    .transition(.opacity)
            }
        }
        .sensoryFeedback(trigger: checks.worst == .blocker && checked) { _, blocked in blocked ? .warning : nil }
    }

    private var heroSkeleton: some View {
        VStack(spacing: 6) {
            Squircle().fill(Theme.raised).frame(width: 112, height: 112).padding(.bottom, 10)
            Text("App name").font(.title.bold())
            Text("Build 1.0").font(.body).foregroundStyle(.secondary)
            Capsule().fill(Theme.raised).frame(height: 50)
                .padding(.horizontal, 8)
                .padding(.top, 20)
            Spacer()
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 8)
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
    }

    // MARK: Other builds

    /// One row per distinct build: its own cleaned name and version ("YTKACE 1.2.2"), or the app and its version
    /// for a plain build. Duplicates (same build from several uploaders, older iOS ports) are collapsed upstream.
    private func otherBuilds(_ others: [CatalogueBuild], group: AppGroup, margin: CGFloat,
                             select: @escaping (CatalogueBuild) -> Void) -> some View {
        let shown = showAllBuilds ? others : Array(others.prefix(8))
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Other builds")
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                    Button { select(b) } label: {
                        HStack(spacing: 12) {
                            Text(group.variant(of: b) ?? "\(group.name) \(b.version)")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) {
                        if i < shown.count - 1 {
                            Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 20)
                        }
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .padding(.horizontal, margin)
            if others.count > shown.count {
                Button("Show all \(others.count)") { withAnimation(Theme.smooth) { showAllBuilds = true } }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, margin + 20)
                    .padding(.top, 4)
            }
        }
    }
}

/// The page's one lime action. Get becomes live progress in place, then Open.
struct PrimaryGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    var blocked = false

    var body: some View {
        let state = model.getState(bundleID: build.bundleID, version: build.version)
        ZStack {
            switch state {
            case .progress:
                Group {
                    if let s = model.session(for: build.bundleID) {
                        LiveProgressCapsule(session: s)
                    } else {
                        ProgressCapsule(progress: 0, label: "")
                    }
                }
                .onTapGesture { model.showInstallSheet = true }
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .open:
                PrimaryButton(title: "Open") { model.open(build.bundleID) }
            case .update:
                PrimaryButton(title: "Update", enabled: !blocked) { model.get(build) }
            case .get:
                PrimaryButton(title: "Get", enabled: !blocked) { model.get(build) }
            case .blocked:
                VStack(spacing: 8) {
                    PrimaryButton(title: "Get", enabled: false) {}
                    Text("Another install is running").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .animation(Theme.morph, value: state)
    }
}

/// ProgressCapsule following a running session. Reads the stage and progress here, not in the page.
struct LiveProgressCapsule: View {
    let session: InstallSession

    var body: some View {
        ProgressCapsule(progress: session.progress, label: label)
    }

    private var label: String {
        for step in InstallSession.Step.allCases where session.state(of: step) == .active {
            return session.label(for: step)
        }
        return session.label(for: .sign)
    }
}

/// A 50pt capsule that fills with lime. Text is black over lime and primary over the track.
/// The track is the same glass as the Get button it replaces, so Get reads as filling up in place.
struct ProgressCapsule: View {
    var progress: Double
    var label: String

    var body: some View {
        GeometryReader { geo in
            let w = max(50, geo.size.width * progress)
            ZStack(alignment: .leading) {
                Color.clear.glassCapsule(interactive: false)
                content.foregroundStyle(.primary)
                Capsule().fill(Theme.lime).frame(width: w)
                content.foregroundStyle(.black)
                    .mask(alignment: .leading) { Capsule().frame(width: w) }
            }
            .animation(.linear(duration: 0.25), value: progress)
        }
        .frame(height: 50)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private var content: some View {
        HStack(spacing: 8) {
            Text(label).font(.headline)
            Text("\(Int((progress * 100).rounded()))%")
                .font(Mono.font(.headline, weight: .medium))
                .contentTransition(.numericText(value: progress))
        }
        .frame(maxWidth: .infinity)
    }
}

/// Flips `show` once the scroll offset passes `threshold` (iOS 18+; earlier systems keep the bar empty).
struct TitleOnScroll: ViewModifier {
    @Binding var show: Bool
    var threshold: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top > threshold
            } action: { _, past in
                withAnimation(.smooth(duration: 0.25)) { show = past }
            }
        } else {
            content
        }
    }
}
