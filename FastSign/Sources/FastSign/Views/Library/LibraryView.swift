import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmForget: InstalledApp?
    /// A new certificate landing from Add Certificate: its pass starts where the sheet's pass was.
    @State private var passOffset: CGFloat = 0
    @State private var stackTop: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PageHeader(title: "Library") {
                        HeaderCircleButton(systemImage: "gearshape", label: "Settings") { model.librarySheet = .settings }
                    }
                    if layout.columns {
                        // iPad, wide: the pass on the left, the apps beside it.
                        HStack(alignment: .top, spacing: PageLayout.panelGap) {
                            certificate
                                .frame(width: PageLayout.leadColumn)
                                .padding(.top, 8)
                                .zIndex(1)
                            VStack(alignment: .leading, spacing: 0) { apps(margin: 0) }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .environment(\.pageLayout, PageLayout(margin: 0, width: layout.width, regular: true))
                        .padding(.horizontal, layout.margin)
                    } else {
                        certificate
                            .padding(.horizontal, layout.margin)
                            .padding(.top, 8)   // Browse's first block sits 22 under the header too
                            .padding(.bottom, Theme.groupGap)
                            .zIndex(1)          // a landing pass flies over the apps
                        apps(margin: layout.margin)
                    }
                }
                .padding(.bottom, 24)
                .animation(Theme.smooth, value: model.activeCertificate)
                .animation(Theme.smooth, value: model.certificates.count)
            }
            .background(Theme.canvas)
            .navigationTitle("Library")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .navigationDestination(for: ListRoute.self) { list in
                switch list {
                case .sources: SourcesView()
                case .trending: TrendingListView()
                case .latest: LatestListView()
                }
            }
            .onAppear { model.refreshEngine() }
            .onChange(of: model.landing) { _, landing in land(landing) }
            .sheet(item: $model.librarySheet) { sheet in
                Group {
                    switch sheet {
                    case .certificates: CertificatesSheet()
                    case .settings: SettingsSheet()
                    }
                }
                .padSheet()
            }
            // Phone (and compact iPad): the dialog as it always was. Regular iPad: it hangs off the row (removeDialog).
            .confirmationDialog("Remove from Library?", isPresented: Binding(get: { confirmForget != nil && !layout.regular },
                                                                              set: { if !$0 { confirmForget = nil } }),
                                titleVisibility: .visible, presenting: confirmForget) { app in
                Button("Remove", role: .destructive) { model.removeRecord(app) }
            } message: { _ in
                Text("The app stays on your Home Screen.")
            }
        }
    }

    /// The certificate needs doing something about, so its Replace takes the screen's one lime.
    private var certificateNeedsAction: Bool {
        guard let c = model.activeCertificate else { return true }
        return PassStatus(c).isProblem
    }

    // MARK: Certificate

    @ViewBuilder private var certificate: some View {
        if let c = model.activeCertificate {
            let status = PassStatus(c)
            VStack(alignment: .leading, spacing: 16) {
                PassStack(certificate: c, count: model.certificates.count, passOffset: passOffset) {
                    model.librarySheet = .certificates
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { stackTop = $0 }
                if let advice = status.advice {
                    // Side by side; stacked once large text would squeeze the sentence.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            adviceText(advice).fixedSize()
                            Spacer(minLength: 8)
                            replaceButton
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            adviceText(advice)
                            replaceButton
                        }
                    }
                    .frame(minHeight: 44)
                    .transition(.opacity)
                }
            }
        } else {
            EmptyPass { model.showCertificateSheet = true }
        }
    }
    /// becomes the stack's edges. Reduce Motion keeps the plain cross-fade.
    private func land(_ landing: AppModel.Landing?) {
        guard let from = landing?.from, !reduceMotion, from.height > 0 else { return }
        let edges = CGFloat(min(max(model.certificates.count - 1, 0), 2))
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { passOffset = from.minY - (stackTop + edges * 8) }
        withAnimation(.spring(duration: 0.65, bounce: 0.12)) { passOffset = 0 }
    }

    private func adviceText(_ advice: String) -> some View {
        Text(advice)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var replaceButton: some View {
        Button("Replace") { model.showCertificateSheet = true }
            .buttonStyle(RowButtonStyle(lime: true))
            .accessibilityHint("Add a new certificate")
    }

    // MARK: Apps

    /// `margin` is the page's, or 0 inside the iPad's right column.
    @ViewBuilder private func apps(margin: CGFloat) -> some View {
        SectionHeader(title: "Apps").padding(.bottom, 4)
        if model.library.isEmpty {
            LibraryEmpty()
                .padding(.horizontal, margin)
                .padding(.top, 8)
        } else {
            let ordered = model.libraryOrdered
            // At most one lime fill per screen: the first update, unless the certificate's Replace has it.
            let limeID = certificateNeedsAction ? nil : ordered.first { model.update(for: $0) != nil }?.id
            LazyVStack(spacing: 0) {
                ForEach(Array(ordered.enumerated()), id: \.element.id) { i, app in
                    libraryRow(app, last: i == ordered.count - 1, lime: app.id == limeID)
                }
            }
            .padding(.horizontal, margin)
        }
    }

    private func libraryRow(_ app: InstalledApp, last: Bool, lime: Bool) -> some View {
        let update = model.update(for: app)
        let subtitle: String = {
            if let update {
                return model.updateKeepsData(app) ? "\(update.version), keeps your data" : update.version
            }
            return [app.variant, app.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        }()
        return NavigationLink(value: AppRoute(groupKey: app.originalBundleID.lowercased(), buildID: update?.id)) {
            AppRow(iconURL: app.iconURL, iconData: app.iconPNG, title: app.name,
                   subtitle: subtitle, showsSeparator: !last) {
                if let s = model.session(for: app.originalBundleID), s.isRunning {
                    LiveRing(session: s).frame(width: 74)
                } else if let update {
                    Button("Update") { model.get(update) }
                        .buttonStyle(RowButtonStyle(lime: lime))
                        .disabled(model.isBusy)
                        .accessibilityLabel("Update \(app.name)")
                } else {
                    Button("Open") { model.open(app) }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("Open \(app.name)")
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove from Library", systemImage: "minus.circle", role: .destructive) { confirmForget = app }
        }
        .modifier(removeDialog(for: app))
    }

    /// Regular iPad: "Remove from Library?" is a popover, so it points at the row it's about. It never
    /// presents in compact width, where the stack-level dialog above does instead.
    private func removeDialog(for app: InstalledApp) -> RowRemoveDialog {
        RowRemoveDialog(isPresented: Binding(get: { layout.regular && confirmForget?.id == app.id },
                                             set: { if !$0 { confirmForget = nil } })) {
            model.removeRecord(app)
        }
    }
}

/// No apps yet: four empty icon slots, one line and the way to Browse.
private struct LibraryEmpty: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { _ in
                    Squircle().fill(Color.primary.opacity(0.06)).frame(width: 48, height: 48)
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
                .padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, Theme.margin)
        .background(Theme.quietCard, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FastSign")
                        Text("fastsign.dev").font(Mono.font(.subheadline)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Built in").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.catalogue.sources) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).lineLimit(1)
                        Text(s.url.host() ?? s.url.absoluteString)
                            .font(Mono.font(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { model.catalogue.removeSource(s) }
                    }
                }
                Button("Add Source") { adding = true }
            } footer: {
                Text("Any AltStore-format source.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Sources")
        .sheet(isPresented: $adding) { AddSourceSheet().padSheet() }
        .refreshable { await model.catalogue.loadUserSources() }
    }
}

private struct RowRemoveDialog: ViewModifier {
    @Binding var isPresented: Bool
    let remove: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Remove from Library?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text("The app stays on your Home Screen.")
        }
    }
}
