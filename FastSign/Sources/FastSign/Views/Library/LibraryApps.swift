import SwiftUI

// Library's apps, direction D "Triage": what needs you first, as full
// rows with one action and the reason in words; everything else as a Home Screen grid grouped by the day those
// apps stop opening. No badges: an app with an update shows nothing extra in the grid, it's already in Needs you.

/// The grid's columns: about 96 wide on a phone (four across), as many as fit on iPad, fewer with large text.
private struct TileColumns {
    static func items(min: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: min), spacing: 8, alignment: .top)]
    }
}

// MARK: - Needs you

/// #141414, radius 26, 16 inside; 72 pt rows (more with large text or a two-line reason).
struct NeedsYouCard: View {
    let needs: [LibraryTriage.Need]
    /// The screen's one lime fill: the first update that keeps data, unless the pass's Replace has it.
    let limeID: String?
    @Binding var confirmForget: InstalledApp?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(needs.enumerated()), id: \.element.id) { i, need in
                NeedRow(need: need, lime: need.id == limeID, last: i == needs.count - 1, confirmForget: $confirmForget)
            }
        }
        .padding(.horizontal, Theme.margin)
        .background(Theme.quietCard, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

private struct NeedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let need: LibraryTriage.Need
    let lime: Bool
    let last: Bool
    @Binding var confirmForget: InstalledApp?

    private var app: InstalledApp { need.app }
    private var dead: Bool { need.kind == .revoked || need.kind == .ended }
    private var buildID: String? {
        if case .update(let b, _) = need.action { return b.id }
        return nil
    }

    var body: some View {
        NavigationLink(value: AppRoute(groupKey: app.originalBundleID.lowercased(), buildID: buildID)) {
            HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                AppIcon(url: app.iconURL, data: app.iconPNG, size: 48)
                    .opacity(dead ? 0.45 : 1)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        words
                        if typeSize.isAccessibilitySize { action }
                    }
                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                        action
                    }
                }
                .padding(.vertical, 12)
                .frame(minHeight: 72)
                .overlay(alignment: .bottom) {
                    if !last { Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { LibraryAppMenu(app: app) { confirmForget = app } }
        .modifier(TileRemoveDialog(app: app, confirmForget: $confirmForget))
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(app.name)
                .font(.body.weight(.semibold))
                .lineLimit(1)
            Text(need.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.name). \(need.reason).")
    }

    @ViewBuilder private var action: some View {
        if let s = model.session(for: app.originalBundleID), s.isRunning {
            Button { model.showInstallSheet = true } label: {
                LiveRing(session: s).frame(width: 74, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Installing \(app.name)")
        } else {
            switch need.action {
            case .update(let build, _):
                Button("Update") { model.update(app, to: build) }
                    .buttonStyle(RowButtonStyle(lime: lime && !need.clearsData))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isBusy)
                    .accessibilityLabel("Update \(app.name)")
            case .reinstall:
                Button("Reinstall") { model.reinstall(app) }
                    .buttonStyle(RowButtonStyle(lime: false))   // never lime: it may need a delete first (clearsData)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isBusy)
                    .accessibilityLabel("Reinstall \(app.name)")
                    .accessibilityHint("Signs it again with \(model.activeCertificate.map(Pass.holder) ?? "the active certificate")")
            case nil:
                EmptyView()
            }
        }
    }
}

// MARK: - Grid

/// One signer's apps: "Works until 15 Jul 2027" and the holder (when headers show), then the grid.
struct AppGridGroup: View {
    let group: LibraryTriage.Group
    let showsHeader: Bool
    let sharedNames: Set<String>
    @Binding var confirmForget: InstalledApp?
    @ScaledMetric(relativeTo: .caption) private var tileMin: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showsHeader { header }
            LazyVGrid(columns: TileColumns.items(min: tileMin), alignment: .leading, spacing: 16) {
                ForEach(group.apps) { app in
                    AppTile(app: app, showsVersion: sharedNames.contains(app.name.lowercased()),
                            confirmForget: $confirmForget)
                }
            }
        }
    }

    private var title: String {
        guard let end = group.signer.expires else { return "End date unknown" }
        return "Works until " + end.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline).fixedSize()
                Spacer(minLength: 8)
                holder.lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                holder
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var holder: some View {
        if let h = group.signer.holder {
            Text(h).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// A Home Screen icon: 64 pt, the display name under it at 12 pt, and the version too when another app has
/// the same name (two copies look identical otherwise). Tap: the app's page. Hold: Open, Reinstall,
/// Show in Browse, Remove from Library.
private struct AppTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let app: InstalledApp
    let showsVersion: Bool
    @Binding var confirmForget: InstalledApp?

    var body: some View {
        NavigationLink(value: AppRoute(groupKey: app.originalBundleID.lowercased())) {
            VStack(spacing: 8) {
                AppIcon(url: app.iconURL, data: app.iconPNG, size: 64)
                    .overlay { progress }
                VStack(spacing: 0) {
                    Text(app.name)
                        .font(.caption)
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    if showsVersion {
                        Text(app.version)
                            .font(Mono.font(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contextMenu { LibraryAppMenu(app: app) { confirmForget = app } }
        .modifier(TileRemoveDialog(app: app, confirmForget: $confirmForget))
        .accessibilityLabel(app.name)
        .accessibilityValue(showsVersion ? "Version \(app.version)" : "")
        .accessibilityHint("Shows its page")
    }

    /// A Reinstall started from the menu: the ring sits on the icon until it's done.
    @ViewBuilder private var progress: some View {
        if let s = model.session(for: app.originalBundleID), s.isRunning {
            ZStack {
                Squircle().fill(.black.opacity(0.45))
                LiveRing(session: s)
            }
            .accessibilityHidden(true)
        }
    }
}

/// The long-press menu on any Library app, reusing the existing actions.
struct LibraryAppMenu: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let remove: () -> Void

    var body: some View {
        Button("Open", systemImage: "arrow.up.forward.app") { model.open(app) }
        if model.activeCanSign, model.canReinstall(app) {
            Button("Reinstall", systemImage: "arrow.clockwise") { model.reinstall(app) }
                .disabled(model.isBusy)
        }
        if model.catalogue.group(for: app.originalBundleID) != nil {
            Button("Show in Browse", systemImage: "square.grid.2x2") { model.showInBrowse(app) }
        }
        Divider()
        Button("Remove from Library", systemImage: "minus.circle", role: .destructive, action: remove)
    }
}

/// Regular iPad: "Remove from Library?" points at the tile or row it's about. Compact width uses the
/// page's own dialog.
private struct TileRemoveDialog: ViewModifier {
    @Environment(\.pageLayout) private var layout
    let app: InstalledApp
    @Binding var confirmForget: InstalledApp?

    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.modifier(RowRemoveDialog(isPresented: Binding(get: { layout.regular && confirmForget?.id == app.id },
                                                               set: { if !$0 { confirmForget = nil } })) {
            model.removeRecord(app)
        })
    }
}

// MARK: - Empty

/// No apps yet: a grid of ghost icons, one line and the way to Browse.
struct LibraryEmpty: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .caption) private var tileMin: CGFloat = 76

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: TileColumns.items(min: tileMin), alignment: .leading, spacing: 16) {
                ForEach(0..<8, id: \.self) { _ in
                    Squircle().fill(Color.primary.opacity(0.06))
                        .frame(width: 64, height: 64)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)   // where a name would sit
                }
            }
            .accessibilityHidden(true)
            Text("Apps you get appear here")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
            Button("Browse") { model.tab = .browse }
                .font(.body.weight(.semibold))
                .controlSize(.large)
                .glassAction()
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity)
    }
}
