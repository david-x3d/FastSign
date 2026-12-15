import SwiftUI

// Library's apps, direction D "Triage": what needs you, as full rows with
// one action and the reason in words. Everything else is one summary line and the manage list (LibraryManage.swift):
// the icon grid went, as those icons couldn't be used for anything.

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
            Button("Show in Discover", systemImage: "square.grid.2x2") { model.showInBrowse(app) }
        }
        Divider()
        Button("Remove from Library", systemImage: "minus.circle", role: .destructive, action: remove)
    }
}

/// Regular iPad: "Remove from Library?" points at the row it's about. Compact width uses the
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
