import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmForget: InstalledApp?
    /// A new certificate landing from Add Certificate: its pass starts where the sheet's pass was.
    @State private var passOffset: CGFloat = 0
    @State private var stackTop: CGFloat = 0
    @State private var fanOpen = false

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.libraryPath) {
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
                        apps(margin: layout.margin).followsCertificateFan(fanOpen)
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
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .manage: LibraryManageView()
                }
            }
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
                    case .settings: SettingsSheet()
                    }
                }
                .padSheet()
            }
            // Phone (and compact iPad): the dialog as it always was. Regular iPad: it hangs off the tile or row (TileRemoveDialog).
            .confirmationDialog("Remove from Library?", isPresented: Binding(get: { confirmForget != nil && !layout.regular },
                                                                              set: { if !$0 { confirmForget = nil } }),
                                titleVisibility: .visible, presenting: confirmForget) { app in
                Button("Remove", role: .destructive) { model.removeRecord(app) }
            } message: { _ in
                Text("The app stays on your Home Screen.")
            }
        }
    }

    /// The certificate needs doing something about, so its Replace takes the screen's one lime (unless Reinstall all
    /// is up: moving the apps to a healthy certificate is the thing to do then).
    private var certificateNeedsAction: Bool {
        guard let c = model.activeCertificate else { return true }
        return PassStatus(c).isProblem
    }

    // MARK: Certificate

    @ViewBuilder private var certificate: some View {
        if let c = model.activeCertificate {
            let status = PassStatus(c)
            VStack(alignment: .leading, spacing: 16) {
                CertificateFan(open: $fanOpen, passOffset: passOffset)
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
                    .followsCertificateFan(fanOpen)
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
            .buttonStyle(RowButtonStyle(lime: !reinstallHoldsLime))
            .accessibilityHint("Add a new certificate")
    }

    // MARK: Apps

    /// Reinstall all is up (an offer or a run): it holds the screen's lime, so Replace and Needs you go without.
    private var reinstallHoldsLime: Bool {
        if let run = model.reinstallRun { return run.isActive || run.paused != nil }
        return model.reinstallOffer() != nil
    }

    /// Reinstall all when it applies, Needs you only when something does, then one summary line that opens the
    /// manage list. `margin` is the page's, or 0 inside the iPad's right column.
    @ViewBuilder private func apps(margin: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Theme.groupGap) {
            if let run = model.reinstallRun {
                ReinstallProgressCard(run: run)
                    .padding(.horizontal, margin)
                    .transition(.opacity)
            } else if let offer = model.reinstallOffer() {
                ReinstallOfferCard(offer: offer)
                    .padding(.horizontal, margin)
                    .transition(.opacity)
            }
            if model.library.isEmpty {
                LibraryEmpty()
                    .padding(.horizontal, margin)
            } else {
                let triage = model.libraryTriage()
                if !triage.needs.isEmpty {
                    // At most one lime fill per screen: the first update that keeps data, unless Replace or
                    // Reinstall all has it.
                    let limeID = certificateNeedsAction || reinstallHoldsLime
                        ? nil : triage.needs.first { $0.isUpdateKeepingData }?.id
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader(title: "Needs you")
                        NeedsYouCard(needs: triage.needs, limeID: limeID, confirmForget: $confirmForget)
                            .padding(.horizontal, margin)
                    }
                }
                LibrarySummary(triage: triage)
                    .padding(.horizontal, margin)
            }
        }
        .animation(Theme.smooth, value: model.reinstallRun == nil)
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

struct RowRemoveDialog: ViewModifier {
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
