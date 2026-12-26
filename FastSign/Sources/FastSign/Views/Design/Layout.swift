import SwiftUI
import UIKit

/// How a page is laid out on iPad.
///
/// On iPhone, and in small iPad windows, all of this stays at the default. Only a big iPad window changes it. So if
/// something looks wrong on iPhone, it isn't this.
struct PageLayout: Equatable {
    /// How far everything is from the edge: 16 on iPhone, 24 or 32 on iPad.
    var margin: CGFloat = Theme.margin
    /// The tab content's width (beside the sidebar when it shows). 0 until measured.
    var width: CGFloat = 0
    /// A regular-width window. False on every iPhone and in compact iPad windows.
    var regular = false

    /// Whether two lists fit next to each other.
    var twoUp: Bool { regular && width >= 700 }
    /// Room for the app page's two columns: 400 + 48 + a right column of at least about 360.
    var columns: Bool { regular && width >= 872 }

    /// Between side-by-side panels inside content: one 32 section gap plus 16.
    static let panelGap: CGFloat = 48
    /// The app page's left column (hero, Get, facts).
    static let leadColumn: CGFloat = 400

    static let phone = PageLayout()
}

private struct PageLayoutKey: EnvironmentKey {
    static let defaultValue = PageLayout.phone
}

extension EnvironmentValues {
    var pageLayout: PageLayout {
        get { self[PageLayoutKey.self] }
        set { self[PageLayoutKey.self] = newValue }
    }
}

extension Device {
    /// Never changes while the app runs, so it's fine to use in an if.
    @MainActor static let isPad = UIDevice.current.userInterfaceIdiom == .pad
}

/// Measures the page on iPad. It only changes numbers and never swaps views, so you don't lose your place when you
/// resize the window.
struct PageLayoutReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ViewState private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .environment(\.pageLayout, Self.layout(sizeClass: sizeClass, width: width))
    }

    /// 16 when small, 24 below 800 wide, otherwise 32.
    static func layout(sizeClass: UserInterfaceSizeClass?, width: CGFloat) -> PageLayout {
        guard sizeClass == .regular else { return .phone }
        return PageLayout(margin: width > 0 && width < 800 ? 24 : 32, width: width, regular: true)
    }
}

/// Sheets on iPad are a small window in the middle, so what's inside should look like it does on a phone.
struct PadSheet: ViewModifier {
    func body(content: Content) -> some View {
        if Device.isPad, #available(iOS 18, *) {
            content
                .presentationSizing(.form)
                .environment(\.pageLayout, .phone)
        } else {
            content
        }
    }
}

extension View {
    func padSheet() -> some View { modifier(PadSheet()) }
}
