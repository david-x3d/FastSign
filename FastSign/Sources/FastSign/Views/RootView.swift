import SwiftUI
import UIKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPad in a regular window: the install shows as a centred form sheet. Chosen when it opens and held while it's
    /// up, so a resize never re-presents it. Always false on iPhone.
    @ViewState private var installAsSheet = false

    var body: some View {
        @Bindable var model = model
        tabs
            .background(Theme.canvas.ignoresSafeArea())
            #if DEBUG
            .overlay(alignment: .center) {
                if DownloadTest.on {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text("DLTEST " + DownloadTest.line).font(.caption.monospaced()).padding(8).background(.red)
                    }
                }
            }
            #endif
            .task {
                await model.catalogue.load()
                if UIApplication.shared.applicationState != .background { model.keeper.start() }
            }
            .task {
                // After the first frame, so a link that opened FastSign has put its own screen up.
                try? await Task.sleep(for: .seconds(1))
                model.offerEarlyAccess()
                model.offerFasterSigning()
            }
            .task {
                // "FastSign 1.3 is available", never over onboarding, the early access note, a lens or a Get.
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
                // `-FSSelfUpdate <link> -FSSelfUpdateAuto YES`: the self-update starts by itself.
                if UserDefaults.standard.bool(forKey: "FSSelfUpdateAuto"), !model.lensStarted {
                    model.lensStarted = true
                    Task { await model.autoStartSelfUpdate() }
                }
                if let link = UserDefaults.standard.string(forKey: "FSOpenURL"), let url = URL(string: link), !model.lensStarted {
                    model.lensStarted = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        model.handle(url: url)
                    }
                }
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.noteLateLandings()
                    model.refreshEngine()   // apps deleted or installed while away, certificates checked
                    model.keeper.start()
                    Task { await model.launchSelfUpdateCheck() }
                    Task {
                        // A link that brought FastSign forward puts its own screen up first.
                        try? await Task.sleep(for: .seconds(1))
                        model.offerEarlyAccess()
                        model.offerFasterSigning()
                    }
                }
                // FastSign doesn't restore navigation, so after iOS ends it (or a crash) the next launch starts on
                // Discover. Without this, iOS shows the last screen's snapshot while FastSign starts, which looks like
                // FastSign reopening an app page by itself.
                if phase == .background {
                    UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch()
                    model.keeper.stop()
                    BackgroundRefresh.schedule()
                    #if DEBUG
                    BackgroundRefresh.runNowIfAsked()
                    #endif
                }
            }
            .fullScreenCover(isPresented: Binding(get: { model.showInstallSheet && !installAsSheet },
                                                  set: { model.showInstallSheet = $0 }),
                             onDismiss: { model.endedSessionClosed() }) {
                if let session = model.session {
                    // Reinstall all hands the screen from one app to the next: a fresh view per session.
                    InstallScreen(session: session).id(session.id)
                }
            }
            .modifier(PadInstallSheet(isPresented: Binding(get: { model.showInstallSheet && installAsSheet },
                                                           set: { model.showInstallSheet = $0 })))
            .onChange(of: sizeClass, initial: true) { _, _ in
                if !model.showInstallSheet { choosePresentation() }
            }
            .onChange(of: model.showInstallSheet) { _, shown in
                if !shown { choosePresentation() }
            }
            .fullScreenCover(isPresented: $model.showOnboarding) {
                WelcomeView()
            }
            .sheet(isPresented: $model.showEarlyAccess, onDismiss: { model.earlyAccessClosed() }) {
                EarlyAccessSheet().padSheet()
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
                    case .certificate(let files):
                        NavigationStack { CertificateImportView(initialFiles: files) }
                    }
                }
                .padSheet()
            }
            .alert("Install didn't finish", isPresented: Binding(isPresent: $model.interruptedNotice)) {
                if let attempt = AttemptLog.store.all().first {
                    Button("Copy Log") { UIPasteboard.general.string = AttemptLog.report(attempt) }
                }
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
            .alert(model.fasterSigningOffer?.title ?? "FastSign", isPresented: Binding(get: { model.fasterSigningOffer != nil },
                                                                                      set: { if !$0 { model.fasterSigningOffer = nil } })) {
                Button("Turn On") { FasterSigningOffer().turnOn() }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text(model.fasterSigningOffer?.message ?? "")
            }
            .alert("FastSign \(model.selfUpdate.prompt?.version?.title ?? "") is available",
                   isPresented: Binding(get: { model.selfUpdate.prompt != nil && model.selfUpdate.notice == nil
                                            && model.interruptedNotice == nil && model.fasterSigningOffer == nil },
                                        set: { if !$0 { model.selfUpdate.prompt = nil } }),
                   presenting: model.selfUpdate.prompt) { offer in
                Button(SelfUpdateLive.updatesItself ? "Update" : "Open Website") { model.startPromptedSelfUpdate(offer) }
                Button("Skip This Version") { model.selfUpdate.skip(offer) }
                Button("Later", role: .cancel) { model.selfUpdate.later() }
            } message: { offer in
                if SelfUpdateLive.updatesItself {
                    Text(offer.notes ?? "A newer version of FastSign is ready. Your certificates and apps stay.")
                } else {
                    Text(SelfUpdate.browserSteps(iOSMajor: SelfUpdateLive.iOSMajor))
                }
            }
            .alert("Certificate ID unavailable", isPresented: Binding(isPresent: $model.certificateIDError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.certificateIDError ?? "")
            }
            .alert("Couldn't open that", isPresented: Binding(isPresent: $model.importError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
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

    private func choosePresentation() {
        installAsSheet = Device.isPad && sizeClass == .regular
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var model = model
        if #available(iOS 18, *), Device.isPad {
            PadTabView()
        } else if #available(iOS 18, *) {
            TabView(selection: $model.tab) {
                Tab("Discover", systemImage: "square.grid.2x2.fill", value: AppTab.browse) { DiscoverView() }
                Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) { LibraryView() }
                Tab(value: AppTab.search, role: .search) { SearchView() }
            }
            .modifier(MinimiseTabBar())
            .modifier(TabBarSearch())
        } else {
            TabView(selection: $model.tab) {
                DiscoverView()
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

/// iOS 26: choosing the search tab brings the keyboard straight up, like Music and the App Store. The `.searchable`
/// modifier itself lives on SearchView's NavigationStack rather than on the TabView: placing `.searchable` on the
/// TabView attaches a search-bar scroll detent to every tab's NavigationStack, causing Discover's top bounce to snap
/// the final 2.67 pt to rest.
private struct TabBarSearch: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.tabViewSearchActivation(.searchTabSelection)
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

    private var fixedTabs: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "FSFixedTabs")
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(fixedTabs ? .never : .onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.showsInstallBar && !inSidebar) {
                    InstallAccessory()
                }
        } else if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(fixedTabs ? .never : .onScrollDown)
        } else {
            content
        }
    }
}

private struct InstallAccessory: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.session {
            Button { model.showInstallSheet = true } label: {
                HStack(spacing: 10) {
                    AppIcon(url: session.request.iconURL, data: session.request.iconPNG, size: 28)
                    Text(session.request.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Group {
                        if session.failure != nil {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.failure)
                        } else if session.isDone {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.limeText)
                        } else {
                            LiveRing(session: session, size: 22, lineWidth: 2.5)
                        }
                    }
                    .font(.system(size: 20))
                    .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(session.request.title), show install")
        }
    }
}

// MARK: - iPad

/// The iPad's tab view: the phone's three tabs plus a sidebar-only Categories section. `.sidebarAdaptable` turns it
/// into a sidebar in a regular window and back into the phone's bottom tab bar in a compact one (the sidebar-only
/// categories then hide). It's one TabView whatever the width, so a resize keeps every tab's state.
@available(iOS 18, *)
private struct PadTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The tab bar is showing as the sidebar (reported by the tab content, which is where SwiftUI says it).
    @ViewState private var sidebarShown = false
    /// The sidebar category last open in a regular window. Kept apart from the selection because the TabView may
    /// move its own selection off a sidebar-only tab as it turns compact, before onChange(of: sizeClass) runs.
    @ViewState private var openCategory: String?

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Discover", systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
                DiscoverView().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            Tab("Library", systemImage: "square.stack.3d.up.fill", value: AppTab.library) {
                LibraryView().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            Tab(value: AppTab.search, role: .search) {
                PadSearchTab().modifier(PadTabContent(sidebarShown: $sidebarShown))
            }
            // On iPad the categories live in the sidebar, by name, and each opens its page.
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
        // The sidebar shows by default in a regular window (the user can still collapse it).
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
            if size == .compact {
                model.clearSidebarCategoryReturn()
                foldCategoryIntoBrowse()
            }
        }
    }

    /// Narrowed to compact with a sidebar category open: the phone has no sidebar, so the category's page and the
    /// app pages above it go on top of Discover's stack, and the tab bar shows Discover. Widening leaves them there.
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

/// On iPad, the search field only lives in the tab bar when the adaptable tab view has collapsed to a bottom bar
/// (compact Split View / Slide Over). In a regular window (sidebar or top bar), SearchView shows its own nav bar.
@available(iOS 18, *)
private struct PadSearchTab: View {
    @Environment(\.tabBarPlacement) private var placement

    var body: some View {
        SearchView(bottomTabs: placement == .bottomBar)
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
                // Up next: the next category's own sidebar row, or Discover when it's one of the few beyond seven
                // that only Discover's menu reaches.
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
                    InstallScreen(session: session).id(session.id).padSheet()
                }
            }
        } else {
            content
        }
    }
}
