import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPad in a regular window: the install shows as a centred form sheet. Chosen when it
    /// opens and held while it's up, so a resize never re-presents it. Always false on iPhone.
    @State private var installAsSheet = false

    var body: some View {
        @Bindable var model = model
        tabs
            .background(Theme.canvas.ignoresSafeArea())
            .task { await model.catalogue.load() }
            .task {
                // E11: "FastSign 1.3 is available", at most once a day, never over onboarding, a lens or a Get.
                try? await Task.sleep(for: .seconds(3))
                await model.launchSelfUpdateCheck()
            }
            #if DEBUG
            .task {
                // Unstructured, so a re-render that restarts this task can't cancel the lens halfway.
                if let lens = UserDefaults.standard.string(forKey: "FSLens"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.openLens(lens) }
                }
                // `-FSOpenURL <link>`: the link as if tapped in Safari (onOpenURL's own path), for on-device checks
                // of fastsign:// links; pymobiledevice3 can launch an app but not open a URL.
                // `-FSSelfUpdate <link> -FSSelfUpdateAuto YES`: the self-update starts by itself (E11 device tests).
                if UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.autoStartSelfUpdate() }
                }
                if let s = UserDefaults.standard.string(forKey: "FSOpenURL"), let url = URL(string: s), !model.lensStarted {
                    model.lensStarted = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        model.handle(url: url)
                    }
                }
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                // Back in the foreground: revalidate the feed (it checks at most every few minutes).
                if phase == .active {
                    model.refreshEngine()   // apps deleted or installed while away, certificates checked
                    Task { await model.catalogue.revalidate() }
                    Task { await model.launchSelfUpdateCheck() }
                }
                // F20: FastSign doesn't restore navigation, so after iOS ends it (or a crash) the next launch starts
                // on Browse. Without this, iOS shows the last screen's snapshot while FastSign starts, which looked
                // like FastSign reopening an app page by itself.
                if phase == .background { UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch() }
            }
            .fullScreenCover(isPresented: Binding(get: { model.showInstallSheet && !installAsSheet },
                                                  set: { model.showInstallSheet = $0 }),
                             onDismiss: { model.endedSessionClosed() }) {
                if let session = model.session {
                    // Reinstall all hands the screen from one app to the next: a fresh view per session.
                    InstallSheet(session: session).id(session.id)
                }
            }
            .modifier(PadInstallSheet(isPresented: Binding(get: { model.showInstallSheet && installAsSheet },
                                                           set: { model.showInstallSheet = $0 })))
            .onChange(of: sizeClass, initial: true) { _, _ in
                if !model.showInstallSheet { installAsSheet = Device.isPad && sizeClass == .regular }
            }
            .onChange(of: model.showInstallSheet) { _, shown in
                if !shown { installAsSheet = Device.isPad && sizeClass == .regular }
            }
            .fullScreenCover(isPresented: $model.showOnboarding) {
                WelcomeView()
            }
            .sheet(isPresented: $model.showCertificateSheet) {
                NavigationStack { CertificateImportView(initialFiles: []) }
                    .padSheet()
            }
            .sheet(item: $model.sourceLink) { request in
                AddSourceSheet(request: request).padSheet()
            }
            .sheet(item: $model.inbound) { inbound in
                Group {
                    switch inbound {
                    case .ipa(let local, let inspection):
                        InspectorSheet(local: local, inspection: inspection)
                    case .certificate(let files):
                        NavigationStack { CertificateImportView(initialFiles: files) }
                    }
                }
                .padSheet()
            }
            .alert("Install didn't finish", isPresented: Binding(get: { model.interruptedNotice != nil },
                                                                set: { if !$0 { model.interruptedNotice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.interruptedNotice ?? "")
            }
            .alert(model.selfUpdate.notice?.title ?? "FastSign", isPresented: Binding(get: { model.selfUpdate.notice != nil },
                                                                                       set: { if !$0 { model.selfUpdate.notice = nil } })) {
                if model.selfUpdate.notice?.showLog == true {
                    Button("Copy Log") { UIPasteboard.general.string = model.selfUpdate.lastLog }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.selfUpdate.notice?.message ?? "")
            }
            .alert("FastSign \(model.selfUpdate.prompt?.version?.short ?? "") is available",
                   isPresented: Binding(get: { model.selfUpdate.prompt != nil && model.selfUpdate.notice == nil
                                            && model.interruptedNotice == nil },
                                        set: { if !$0 { model.selfUpdate.prompt = nil } })) {
                Button("Update") { model.startPromptedSelfUpdate() }
                Button("Skip This Version") { if let o = model.selfUpdate.prompt { model.selfUpdate.skip(o) } }
                Button("Later", role: .cancel) {}
            } message: {
                Text(model.selfUpdate.prompt?.notes ?? "A newer version of FastSign is ready. Your certificates and apps stay.")
            }
            .alert("This copy of FastSign", isPresented: Binding(get: { model.showSelfCheck && model.interruptedNotice == nil
                                                                    && model.selfUpdate.notice == nil },
                                                                set: { if !$0 { model.showSelfCheck = false } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.selfCheckProblem ?? "")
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
            .modifier(WindowDrop())
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var model = model
        if #available(iOS 18, *), Device.isPad {
            PadTabView()
        } else if #available(iOS 18, *) {
            TabView(selection: $model.tab) {
                Tab("Discover", systemImage: "square.grid.2x2.fill", value: AppTab.browse) { BrowseView() }
                Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) { LibraryView() }
                Tab(value: AppTab.search, role: .search) { SearchView() }
            }
            .modifier(MinimiseTabBar())
            .modifier(TabBarSearch())
        } else {
            TabView(selection: $model.tab) {
                BrowseView()
                    .tabItem { Label("Discover", systemImage: "square.grid.2x2.fill") }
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

/// iOS 26: the search tab is a search field in the tab bar. `.searchable` sits on the TabView itself (on the tab's
/// own NavigationStack it was a page search that never reached the bar, so the field didn't show), and choosing the
/// tab brings the keyboard straight up, like Music and the App Store. Before 26, SearchView carries its own field.
private struct TabBarSearch: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        if #available(iOS 26, *) {
            content
                .searchable(text: $model.searchQuery, prompt: SearchPrompt.text)
                .tabViewSearchActivation(.searchTabSelection)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(of: .search) { model.recentSearches.add(model.searchQuery) }
        } else {
            content
        }
    }
}

/// iOS 26: the floating glass tab bar shrinks while scrolling down. On 26.1+, a hidden install rides
/// above it as a bottom accessory (like Music's mini player); tap to bring the install screen back.
private struct MinimiseTabBar: ViewModifier {
    @Environment(AppModel.self) private var model
    /// iPad with the sidebar showing: the install rides at the sidebar's foot instead (PadTabView).
    var inSidebar = false

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.session != nil && !model.showInstallSheet && !inSidebar) {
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

// MARK: - iPad (direction A, Sidebar)

/// The iPad's tab view: the phone's three tabs plus a sidebar-only Categories section. `.sidebarAdaptable` turns it
/// into a sidebar in a regular window and back into the phone's bottom tab bar in a compact one (the sidebar-only
/// categories then hide). It's one TabView whatever the width, so a resize keeps every tab's state.
@available(iOS 18, *)
private struct PadTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The tab bar is showing as the sidebar (reported by the tab content, which is where SwiftUI says it).
    @State private var sidebarShown = false
    /// The sidebar category last open in a regular window. Kept apart from the selection because the TabView may
    /// move its own selection off a sidebar-only tab as it turns compact, before onChange(of: sizeClass) runs.
    @State private var openCategory: String?

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Discover", systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
                BrowseView().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) {
                LibraryView().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            Tab(value: AppTab.search, role: .search) {
                SearchView().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            // Round 2, decision 1: on iPad the categories live here, by name, and each opens its shelf.
            TabSection("Categories") {
                ForEach(model.catalogue.tabShelves) { shelf in
                    Tab(shelf.label, systemImage: shelf.symbol, value: AppTab.category(shelf.id)) {
                        CategoryTab(slug: shelf.id).modifier(PadTabContent(sidebarShown: $sidebarShown))
                    }
                    .tabPlacement(.sidebarOnly)
                }
            }
            .tabPlacement(.sidebarOnly)
        }
        .tabViewStyle(.sidebarAdaptable)
        // Design A: the sidebar shows by default in a regular window (the user can still collapse it).
        .defaultAdaptableTabBarPlacement(.sidebar)
        .modifier(MinimiseTabBar(inSidebar: sidebarShown))
        .modifier(TabBarSearch())
        .tabViewSidebarBottomBar {
            if model.session != nil && !model.showInstallSheet {
                InstallAccessory()
                    .frame(height: 56)
                    .glassCapsule()
                    .transition(.opacity)
            }
        }
        .onChange(of: model.tab) { _, tab in
            if case .category(let slug) = tab {
                openCategory = slug
            } else if sizeClass == .regular {
                openCategory = nil     // left it from the sidebar, not by the window narrowing
            }
        }
        .onChange(of: sizeClass) { _, size in
            if size == .compact { foldCategoryIntoBrowse() }
        }
    }

    /// Narrowed to compact with a sidebar category open: the phone has no sidebar, so the category's page and the
    /// app pages above it go on top of Browse's stack, and the tab bar shows Browse. Widening leaves them there.
    private func foldCategoryIntoBrowse() {
        guard let slug = openCategory else { return }
        openCategory = nil
        model.browsePath.append(CategoryRoute(slug: slug))
        for route in model.categoryPaths[slug] ?? [] { model.browsePath.append(route) }
        model.categoryPaths[slug] = nil
        model.tab = .browse
    }
}

/// One tab's content on iPad: measures its PageLayout and reports whether the tab bar is the sidebar.
@available(iOS 18, *)
private struct PadTabContent: ViewModifier {
    @Environment(\.tabBarPlacement) private var placement
    @Binding var sidebarShown: Bool

    func body(content: Content) -> some View {
        content
            .modifier(PageLayoutReader())
            .onChange(of: placement == .sidebar, initial: true) { _, shown in sidebarShown = shown }
    }
}

/// A sidebar category: its shelf (the category page) as the root of its own stack.
private struct CategoryTab: View {
    @Environment(AppModel.self) private var model
    let slug: String

    var body: some View {
        NavigationStack(path: Binding(get: { model.categoryPaths[slug] ?? [] },
                                      set: { model.categoryPaths[slug] = $0 })) {
            CategoryPageView(slug: slug) { next in
                // Up next: the next category's own sidebar row, or Browse when it's one of the few beyond seven
                // that only Browse's menu reaches.
                if model.catalogue.tabShelves.contains(where: { $0.id == next }) {
                    model.tab = .category(next)
                } else {
                    model.browsePath.append(CategoryRoute(slug: next))
                    model.tab = .browse
                }
            }
                .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
        }
    }
}

/// iPad, regular window: the install as a centred form sheet. iPhone: nothing (the full-screen cover stays).
private struct PadInstallSheet: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        if Device.isPad {
            content.sheet(isPresented: $isPresented, onDismiss: { model.endedSessionClosed() }) {
                if let session = model.session {
                    InstallSheet(session: session).id(session.id).padSheet()
                }
            }
        } else {
            content
        }
    }
}
