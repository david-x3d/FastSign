import SwiftUI
import UIKit

/// The page's iPad layout.
///
/// Every iPad-only branch in the views reads `PageLayout` from the environment. Its default is the phone:
/// 16 pt margins, not regular, not wide. Only `PageLayoutReader` changes it, only RootView's iPad tab view installs
/// that reader, and the reader only says `regular` in a regular-width window. So on every iPhone, and in every
/// compact iPad window (Slide Over, narrow Split View or Stage Manager), the views take exactly the phone's paths.
struct PageLayout: Equatable {
    /// The page's leading and trailing margin: 16 compact, 24 in a narrow regular window, 32 otherwise.
    var margin: CGFloat = Theme.margin
    /// The tab content's width (beside the sidebar when it shows). 0 until measured.
    var width: CGFloat = 0
    /// A regular-width window. False on every iPhone and in compact iPad windows.
    var regular = false

    /// Room for two lists side by side (Most downloaded and Latest, two category shelves across).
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

enum Device {
    /// Fixed for the life of the process, so a branch on it never changes a view's identity at runtime.
    @MainActor static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// "iPad" or "iPhone" for copy. Read from the hardware model so it works off the main actor too.
    static let name: String = {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
}

/// Measures the tab content and publishes its PageLayout (iPad only; RootView installs it on each tab).
/// A modifier, not a branch: crossing the size-class line changes values, never the views' identity, so the
/// tab's navigation and scroll state survive a resize.
struct PageLayoutReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ViewState private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .environment(\.pageLayout, Self.layout(sizeClass: sizeClass, width: width))
    }

    /// Margins: 16 compact, 24 in a regular window under 800 pt wide (a narrow Stage Manager window), else 32.
    static func layout(sizeClass: UserInterfaceSizeClass?, width: CGFloat) -> PageLayout {
        guard sizeClass == .regular else { return .phone }
        return PageLayout(margin: width > 0 && width < 800 ? 24 : 32, width: width, regular: true)
    }
}

/// Sheets on iPad: a centred form sheet, never a stretched full-width one. The content gets the phone's
/// layout back, since a form sheet is compact inside even when the window around it is regular. iPhone: nothing.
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
