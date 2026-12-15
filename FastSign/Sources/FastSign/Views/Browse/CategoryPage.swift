import SwiftUI

/// A category in full colour: the mood washes down from the top, the top app's icon hangs tilted beside a big
/// title, the top three come first with Get, then the rest as "Popular", and the page ends on the next category.
struct CategoryPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    let slug: String
    /// Deals the next category forward (Browse's index follows).
    let next: (String) -> Void
    @State private var scrolled = false

    var body: some View {
        let c = model.catalogue
        Group {
            if let shelf = c.shelf(slug) {
                page(shelf, all: c.categories)
            } else {
                ContentUnavailableView("Nothing here yet", systemImage: "square.grid.2x2")
            }
        }
        .background(Theme.canvas)
        .navigationTitle(c.shelf(slug)?.label ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(c.shelf(slug)?.label ?? "")
                    .font(.headline)
                    .opacity(scrolled ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: scrolled)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func page(_ shelf: CategoryShelf, all: [CategoryShelf]) -> some View {
        let mood = MoodStore.shared.mood(shelf.id)
        let top = model.catalogue.apps(in: shelf, limit: 3)
        // The page lists the top 100: enough to browse, short enough that Up next is still reachable in Games
        // (2,400+ apps). Search covers the long tail.
        let rest = model.catalogue.apps(in: shelf, from: 3, limit: 97)
        return ScrollViewReader { proxy in ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(shelf, lead: top.first, mood: mood)
                VStack(spacing: 0) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { i, g in
                        bigRow(g, rank: i + 1, last: i == top.count - 1)
                    }
                }
                .padding(.horizontal, layout.margin)
                .padding(.bottom, Theme.groupGap)
                if !rest.isEmpty {
                    SectionHeader(title: "Popular").padding(.bottom, 4)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rest.enumerated()), id: \.element.id) { i, g in
                            let b = g.rowBuild
                            NavigationLink(value: AppRoute(groupKey: g.id, buildID: b.id)) {
                                AppRow(iconURL: g.iconURL ?? b.iconURL, title: g.name, subtitle: g.variant(of: b) ?? b.version,
                                       rank: i + 4, showsSeparator: i < rest.count - 1) {
                                    RowGetButton(build: b)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, layout.margin)
                    .padding(.bottom, Theme.groupGap)
                }
                if let after = upNext(after: shelf, in: all) {
                    UpNextCard(shelf: after) { next(after.id) }
                        .padding(.horizontal, layout.margin)
                        .id("upnext")
                }
            }
            .padding(.bottom, 24)
            .background(alignment: .top) { wash(mood) }
        }
        .modifier(ScrolledFlag(scrolled: $scrolled))
        #if DEBUG
        .task {
            guard BrowseLens.scrollToEnd else { return }
            BrowseLens.scrollToEnd = false
            try? await Task.sleep(for: .milliseconds(600))
            proxy.scrollTo("upnext", anchor: .bottom)
        }
        #endif
        }
    }

    private func upNext(after shelf: CategoryShelf, in all: [CategoryShelf]) -> CategoryShelf? {
        guard all.count > 1, let i = all.firstIndex(where: { $0.id == shelf.id }) else { return nil }
        return all[(i + 1) % all.count]
    }

    /// The mood fills the top of the page and settles into the canvas; it runs up under the bar so an
    /// overscroll never shows a seam.
    private func wash(_ mood: Mood) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [
                .init(color: mood.base.color, location: 0),
                .init(color: mood.base.color, location: 0.45),
                .init(color: mood.base.color.opacity(0.6), location: 0.7),
                .init(color: mood.base.color.opacity(0.2), location: 0.88),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            CoverSurface.glowView(mood.lead, center: UnitPoint(x: 0.78, y: 0.42), radius: 360)
            CoverSurface.glowView(mood.far, center: UnitPoint(x: 0.05, y: 0.8), radius: 300)
        }
        .frame(height: 900)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .offset(y: -300)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func hero(_ shelf: CategoryShelf, lead: AppGroup?, mood: Mood) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let lead {
                    AppIcon(url: lead.iconURL ?? lead.newest.iconURL, size: 128)
                        .shadow(color: mood.lead.color.opacity(0.6), radius: 30, y: 8)
                        .rotationEffect(.degrees(10))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: 160)
            .padding(.trailing, 28)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(shelf.label)
                    .font(.system(size: 40, weight: .bold).leading(.tight))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(shelf.count, format: .number)
                    .font(.custom(Mono.regular, size: 17, relativeTo: .body))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .accessibilityLabel("\(shelf.count) apps")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, layout.margin)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .environment(\.colorScheme, .dark)
    }

    private func bigRow(_ g: AppGroup, rank: Int, last: Bool) -> some View {
        let b = g.rowBuild
        return NavigationLink(value: AppRoute(groupKey: g.id, buildID: b.id)) {
            HStack(spacing: 12) {
                AppIcon(url: g.iconURL ?? b.iconURL, size: 64)
                Text("\(rank)")
                    .font(.headline)
                    .monospacedDigit()
                    .frame(minWidth: 14)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.name).font(.body).lineLimit(1)
                        Text(g.variant(of: b) ?? b.version)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    RowGetButton(build: b)
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if !last { Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5) }
                }
            }
            .frame(minHeight: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The next category as a small cover at the end of a category page. Tapping it moves Browse on too.
struct UpNextCard: View {
    let shelf: CategoryShelf
    let action: () -> Void

    var body: some View {
        let mood = MoodStore.shared.mood(shelf.id)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Up next")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.62))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(shelf.label)
                        .font(.title.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    Text(shelf.count, format: .number)
                        .font(.custom(Mono.regular, size: 17, relativeTo: .body))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 96)
            .background {
                ZStack {
                    mood.base.color
                    CoverSurface.glowView(mood.lead, center: UnitPoint(x: 0.85, y: 0.1), radius: 300)
                    CoverSurface.glowView(mood.far, center: UnitPoint(x: 0.1, y: 1), radius: 220)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
        }
        .buttonStyle(PressScale())
        .environment(\.colorScheme, .dark)
        .accessibilityLabel("Up next, \(shelf.label), \(shelf.count) apps")
    }
}

extension CoverSurface {
    /// The cover's eased radial glow as a plain view (category page wash, Up next card).
    static func glowView(_ c: Mood.RGB, center: UnitPoint, radius: CGFloat) -> some View {
        let col = c.color
        return RadialGradient(stops: [
            .init(color: col, location: 0),
            .init(color: col.opacity(0.78), location: 0.22),
            .init(color: col.opacity(0.46), location: 0.46),
            .init(color: col.opacity(0.2), location: 0.7),
            .init(color: col.opacity(0.06), location: 0.88),
            .init(color: col.opacity(0), location: 1),
        ], center: center, startRadius: 0, endRadius: radius)
    }
}

/// Shows the inline title once the hero has scrolled under the bar (iOS 18+; 17 keeps the hero title only).
private struct ScrolledFlag: ViewModifier {
    @Binding var scrolled: Bool
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.contentInsets.top > 200
            } action: { _, now in
                scrolled = now
            }
        } else {
            content
        }
    }
}
