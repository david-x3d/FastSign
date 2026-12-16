import SwiftUI

struct AppRoute: Hashable {
    var groupKey: String
    var buildID: String?
    var fromCard = false
    /// An IPA opened from a file (AppModel.imports): the page reads it instead of the catalogue.
    var local: String? = nil
}

enum ListRoute: Hashable { case trending, latest }

// MARK: - Get state

/// No progress figure in here on purpose: rows re-render when the state changes, and only the live ring
/// (LiveRing, LiveProgressCapsule) follows each tick.
enum GetState: Equatable {
    case get, update, open, progress, blocked
}

extension AppModel {
    func getState(bundleID: String, version: String) -> GetState {
        if let current = session(for: bundleID), current.isRunning { return .progress }
        if isBusy { return .blocked }
        if let record = record(for: bundleID), isInstalled(bundleID) {
            return VersionOrder.newer(version, than: record.version) ? .update : .open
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
                        if let session = model.session(for: build.bundleID) {
                            LiveRing(session: session)
                        } else {
                            ProgressRing(progress: 0)
                        }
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

    private func title(_ state: GetState) -> String {
        switch state {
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
            AppIcon(url: iconURL, data: iconData, size: ThumbMetrics.rowIcon)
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
            // 64 pt at the default size, the cover rows' grid; grows with Dynamic Type instead of clipping. The
            // separator follows.
            .padding(.vertical, 8)
            .frame(minHeight: ThumbMetrics.rowHeight)
            .overlay(alignment: .bottom) {
                if showsSeparator { RowSeparator() }
            }
        }
        .contentShape(Rectangle())
    }
}

/// A catalogue build as an AppRow that opens its app page, named the way every list names it.
struct BuildRow<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let build: CatalogueBuild
    /// Defaults to the build's own name and version, or the app's version.
    var subtitle: String? = nil
    var rank: Int? = nil
    var showsSeparator = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let catalogue = model.catalogue
        NavigationLink(value: AppRoute(groupKey: build.groupKey, buildID: build.id)) {
            AppRow(iconURL: catalogue.iconURL(for: build),
                   title: catalogue.displayName(for: build.bundleID, fallback: NameCleaner.base(build.rawName)),
                   subtitle: subtitle ?? catalogue.variant(of: build) ?? build.version,
                   rank: rank, showsSeparator: showsSeparator, trailing: trailing)
        }
        .buttonStyle(.plain)
    }
}

/// The quiet trailing chevron on a row that only opens a page.
struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(.footnote, weight: .semibold))
            .foregroundStyle(.tertiary)
    }
}

/// `[ ] * [ ]`: the FastSign mark, only for onboarding and empty states.
struct BrandMark: View {
    var body: some View {
        Text("[ ] * [ ]")
            .font(.custom(Mono.medium, size: 22))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct EmptyState: View {
    let title: String

    var body: some View {
        VStack(spacing: 12) {
            BrandMark()
            Text(title).font(.title3.weight(.semibold))
        }
        .padding(32)
        .frame(maxWidth: .infinity)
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

/// Discover while the first feed is on its way: the index block, two pick tiles and a few rows in the real layout.
struct DiscoverSkeleton: View {
    @Environment(\.pageLayout) private var layout
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Theme.card)
                .frame(height: 250)
                .padding(.top, ThumbMetrics.tabHeight)
                .padding(.horizontal, layout.margin)
                .padding(.bottom, Theme.groupGap)
            SectionHeader(title: "Most wanted").unredacted().padding(.bottom, 16)
            HStack(spacing: PickTile.gap) {
                ForEach(0..<2, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card).frame(height: 76)
                }
            }
            .padding(.horizontal, layout.margin)
            .padding(.bottom, Theme.groupGap)
            SectionHeader(title: "Most downloaded", detail: "This week").unredacted().padding(.bottom, 16)
            VStack(spacing: 0) { ForEach(0..<4, id: \.self) { _ in SkeletonRow() } }
                .padding(.horizontal, Theme.margin)
                .cardBackground(Theme.quietCard)
                .padding(.horizontal, layout.margin)
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
    }
}
