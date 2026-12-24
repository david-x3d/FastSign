import SwiftUI

/// The iPad's tab view: the phone's three tabs plus a sidebar-only Categories section. `.sidebarAdaptable` turns it
/// into a sidebar in a regular window and back into the phone's bottom tab bar in a compact one (the sidebar-only
/// categories then hide). It's one TabView whatever the width, so a resize keeps every tab's state.
@available(iOS 18, *)
struct PadTabView: View {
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
            Tab(DiscoverView.title, systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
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
struct PadInstallSheet: ViewModifier {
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
