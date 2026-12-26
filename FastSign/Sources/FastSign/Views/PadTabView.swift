import SwiftUI

/// The tabs on iPad, which can also be a sidebar with the categories in it. It's the same view at every size, so you
/// keep your place when you resize.
@available(iOS 18, *)
struct PadTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Whether the sidebar's showing. Only what's inside the tabs can tell.
    @ViewState private var sidebarShown = false
    /// The category you had open. Kept here because iOS switches away from it before we hear about the resize.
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

    /// The window got too small for a sidebar and you were in a category. Move that page over to Discover, so it
    /// doesn't just disappear.
    private func foldCategoryIntoBrowse() {
        guard let slug = openCategory else { return }
        openCategory = nil
        model.browsePath.append(CategoryRoute(slug: slug))
        for route in model.categoryPaths[slug] ?? [] { model.browsePath.append(route) }
        model.categoryPaths[slug] = nil
        model.tab = .browse
    }
}

/// A tab's contents on iPad. Measures the space, and says if there's a sidebar.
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

/// In a small window the search field is in the tab bar. In a big one the page has its own.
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
                // The next category in the sidebar, or Discover if it isn't in there.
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

/// In a big iPad window the install is a sheet, not the whole screen.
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
