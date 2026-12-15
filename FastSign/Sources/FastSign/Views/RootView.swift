import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        tabs
            .background(Theme.canvas.ignoresSafeArea())
            .task { await model.catalogue.load() }
            #if DEBUG
            .task {
                // Unstructured, so a re-render that restarts this task can't cancel the lens halfway.
                if let lens = UserDefaults.standard.string(forKey: "FSLens"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.openLens(lens) }
                }
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                // Back in the foreground: revalidate the feed (it checks at most every few minutes).
                if phase == .active { Task { await model.catalogue.revalidate() } }
            }
            .fullScreenCover(isPresented: $model.showInstallSheet, onDismiss: { model.endedSessionClosed() }) {
                if let session = model.session {
                    InstallSheet(session: session)
                }
            }
            .fullScreenCover(isPresented: $model.showOnboarding) {
                WelcomeView()
            }
            .sheet(isPresented: $model.showCertificateSheet) {
                NavigationStack { CertificateImportView(initialFiles: []) }
            }
            .sheet(item: $model.inbound) { inbound in
                switch inbound {
                case .ipa(let local, let inspection):
                    InspectorSheet(local: local, inspection: inspection)
                case .certificate(let files):
                    NavigationStack { CertificateImportView(initialFiles: files) }
                }
            }
            .alert("Couldn't open that", isPresented: Binding(get: { model.importError != nil },
                                                             set: { if !$0 { model.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
            .overlay {
                if model.importingIPA {
                    ProgressView("Reading app")
                        .padding(24)
                        .modifier(GlassPanel())
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .animation(Theme.snappy, value: model.importingIPA)
            #if DEBUG
            .overlay(alignment: .top) {
                if let lens = model.backgroundLens { BackgroundLensPanel(lens: lens) }
            }
            #endif
            .sensoryFeedback(.impact(weight: .light), trigger: model.getTaps)
            .sensoryFeedback(.success, trigger: model.successes)
            .sensoryFeedback(.warning, trigger: model.warnings)
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var model = model
        if #available(iOS 18, *) {
            TabView(selection: $model.tab) {
                Tab("Browse", systemImage: "square.grid.2x2.fill", value: AppTab.browse) { BrowseView() }
                Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) { LibraryView() }
                Tab(value: AppTab.search, role: .search) { SearchView() }
            }
            .modifier(MinimiseTabBar())
        } else {
            TabView(selection: $model.tab) {
                BrowseView()
                    .tabItem { Label("Browse", systemImage: "square.grid.2x2.fill") }
                    .tag(AppTab.browse)
                LibraryView()
                    .tabItem { Label("Library", systemImage: "square.stack.3d.up.fill") }
                    .tag(AppTab.library)
                SearchView()
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(AppTab.search)
            }
        }
    }
}

/// iOS 26: the floating glass tab bar shrinks while scrolling down. On 26.1+, a hidden install rides
/// above it as a bottom accessory (like Music's mini player); tap to bring the install screen back.
private struct MinimiseTabBar: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.session != nil && !model.showInstallSheet) {
                    InstallAccessory()
                }
        } else if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}

private struct InstallAccessory: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.session {
            Button { model.showInstallSheet = true } label: {
                HStack(spacing: 10) {
                    AppIcon(url: s.request.iconURL, data: s.request.iconPNG, size: 28)
                    Text(s.request.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Group {
                        if s.failure != nil {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.failure)
                        } else if s.isDone {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.limeText)
                        } else {
                            LiveRing(session: s, size: 22, lineWidth: 2.5)
                        }
                    }
                    .font(.system(size: 20))
                    .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(s.request.title), show install")
        }
    }
}

/// A floating panel: glass on iOS 26, material before.
private struct GlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}
