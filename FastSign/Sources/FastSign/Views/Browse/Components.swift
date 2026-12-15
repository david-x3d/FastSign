import SwiftUI

struct AppRoute: Hashable {
    var groupKey: String
    var buildID: String?
    var fromCard = false
}

enum ListRoute: Hashable { case trending, latest, sources }

// MARK: - Get state

/// No progress figure in here on purpose: rows re-render when the state changes, and only the live ring
/// (LiveRing, LiveProgressCapsule) follows each tick.
enum GetState: Equatable {
    case get, update, open
    case progress
    case blocked
}

extension AppModel {
    func getState(bundleID: String, version: String) -> GetState {
        if let s = session(for: bundleID), s.isRunning { return .progress }
        if isBusy { return .blocked }
        if let r = record(for: bundleID), isInstalled(bundleID) {
            return VersionOrder.newer(version, than: r.version) ? .update : .open
        }
        return .get
    }

    func perform(_ state: GetState, build: CatalogueBuild) {
        switch state {
        case .get, .update: get(build)
        case .open: open(build.bundleID)
        case .progress, .blocked: showInstallSheet = session != nil
        }
    }
}

/// Live progress ring (the only lime in a row while it runs).
struct ProgressRing: View {
    var progress: Double
    var size: CGFloat = 30
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(Theme.raised, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Theme.lime, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: progress)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Theme.limeText)
                .frame(width: size * 0.27, height: size * 0.27)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Installing")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

/// ProgressRing for a running session. The only view that reads the session's progress, so ticks redraw it alone.
struct LiveRing: View {
    let session: InstallSession
    var size: CGFloat = 30
    var lineWidth: CGFloat = 3

    var body: some View {
        ProgressRing(progress: session.progress, size: size, lineWidth: lineWidth)
    }
}

/// The row action: 30pt neutral capsule (Get / Update / Open), or a ring while installing.
struct RowGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    var onTint = false

    var body: some View {
        let state = model.getState(bundleID: build.bundleID, version: build.version)
        Group {
            switch state {
            case .progress:
                Button { model.showInstallSheet = true } label: {
                    Group {
                        if let s = model.session(for: build.bundleID) { LiveRing(session: s) } else { ProgressRing(progress: 0) }
                    }
                    .frame(width: 74, height: 30)
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            default:
                Button(title(state)) { model.perform(state, build: build) }
                    .buttonStyle(RowButtonStyle(onTint: onTint))
                    .disabled(state == .blocked)
                    .opacity(state == .blocked ? 0.5 : 1)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(Theme.morph, value: state)
    }

    private func title(_ s: GetState) -> String {
        switch s {
        case .update: "Update"
        case .open: "Open"
        default: "Get"
        }
    }
}

/// One app per row: icon, name, one short secondary line, one action. Never wraps.
struct AppRow<Trailing: View>: View {
    let iconURL: URL?
    var iconData: Data? = nil
    let title: String
    /// The build's own name and version (or the app's version) in SF: Plex Mono is for fact strips and tables only.
    var subtitle: String? = nil
    var rank: Int? = nil
    var showsSeparator = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: iconURL, data: iconData, size: 52)
            if let rank {
                Text("\(rank)")
                    .font(.headline)
                    .monospacedDigit()
                    .frame(minWidth: 14)
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                trailing()
            }
            // 72 pt at the default size; grows with Dynamic Type instead of clipping. The separator follows.
            .padding(.vertical, 8)
            .frame(minHeight: 72)
            .overlay(alignment: .bottom) {
                if showsSeparator {
                    Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

/// `[ ] * [ ]`: the FastSign mark, only for onboarding and empty states.
struct BrandMark: View {
    var size: CGFloat = 22
    var body: some View {
        Text("[ ] * [ ]")
            .font(.custom(Mono.medium, size: size))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct EmptyState: View {
    let title: String
    var message: String? = nil
    var body: some View {
        VStack(spacing: 12) {
            BrandMark()
            Text(title).font(.title3.weight(.semibold))
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Best Pick card (Artwork)

/// Hand-written Best Pick one-liners. I write these; nothing is generated.
enum BestPickNotes {
    static let byBundleID: [String: String] = [:]
}

/// A dark card with the icon's colour as a soft glow behind it (Artwork's Best Pick, F3): never a flat colour
/// slab, never lime on saturated colour. Always dark, like artwork, in either appearance.
struct BestPickCard: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild

    var body: some View {
        let name = model.catalogue.displayName(for: build.bundleID, fallback: build.rawName)
        let variant = model.catalogue.variant(of: build)
        let icon = model.catalogue.iconURL(for: build)
        PaletteReader(url: icon) { palette in
            ZStack {
                Theme.pickCard
                SoftGlow(palette: palette, center: UnitPoint(x: 0.5, y: 0.4), radius: 230)
                VStack(alignment: .leading, spacing: 0) {
                    // The section is already titled Best Picks: the card carries only my line, if any.
                    if let note = BestPickNotes.byBundleID[build.bundleID.lowercased()] {
                        Text(note)
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 12)
                    AppIcon(url: icon, size: 104)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 12)
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.headline).foregroundStyle(.white).lineLimit(1)
                            if let variant {
                                Text(variant).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        CardGetButton(build: build)
                    }
                }
                .padding(20)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
        .frame(height: 312)
        .accessibilityElement(children: .contain)
    }
}

/// Glass Get floating over artwork. No lime on saturated colour.
struct CardGetButton: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild

    var body: some View {
        let state = model.getState(bundleID: build.bundleID, version: build.version)
        Button {
            model.perform(state, build: build)
        } label: {
            Group {
                switch state {
                case .progress:
                    if let s = model.session(for: build.bundleID) {
                        LiveRing(session: s, size: 24, lineWidth: 3)
                    } else {
                        ProgressRing(progress: 0, size: 24, lineWidth: 3)
                    }
                case .update: Text("Update")
                case .open: Text("Open")
                default: Text("Get")
                }
            }
            .font(.headline)
            .foregroundStyle(.white)
            .frame(minWidth: 56, minHeight: 24)
            .contentTransition(.opacity)
        }
        .glassAction()
        .disabled(state == .blocked)
        .animation(Theme.morph, value: state)
    }
}

// MARK: - Skeletons (instead of spinners)

/// A placeholder app row: same metrics as AppRow, redacted.
struct SkeletonRow: View {
    var body: some View {
        AppRow(iconURL: nil, title: "Placeholder app", subtitle: "Build 1.0") { EmptyView() }
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
    }
}

/// Browse while the first feed is on its way: a banner, the index block and a few rows in the real layout.
struct BrowseSkeleton: View {
    @Environment(\.pageLayout) private var layout
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Theme.card)
                .frame(height: 112)
                .padding(.trailing, 40)
                .padding(.horizontal, layout.margin)
                .padding(.bottom, Theme.groupGap)
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Theme.card)
                .frame(height: 256)
                .padding(.top, ThumbMetrics.tabHeight)
                .padding(.horizontal, layout.margin)
                .padding(.bottom, Theme.groupGap)
            SectionHeader(title: "Top this week").unredacted().padding(.bottom, 4)
            VStack(spacing: 0) { ForEach(0..<4, id: \.self) { _ in SkeletonRow() } }
                .padding(.horizontal, layout.margin)
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
    }
}
