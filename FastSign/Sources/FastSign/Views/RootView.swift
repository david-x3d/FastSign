import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        tabs
            .background(Theme.canvas.ignoresSafeArea())
            .task { await model.catalogue.load() }
            .onChange(of: scenePhase) { _, phase in
                // Back in the foreground: revalidate the feed (it checks at most every few minutes).
                if phase == .active { Task { await model.catalogue.revalidate() } }
            }
            .fullScreenCover(isPresented: $model.showInstallSheet) {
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
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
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

/// iOS 26: the floating glass tab bar shrinks while scrolling down.
private struct MinimiseTabBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
