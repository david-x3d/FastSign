import SwiftUI

/// A category in full colour: the mood washes down from the top, the top app's icon hangs tilted beside a big
/// title, the top three come first with Get, then the rest as "Popular", and the page ends on the next category.
struct CategoryPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout
    @Environment(\.tintedCard) private var card
    let slug: String
    /// Deals the next category forward (Discover's index follows).
    let next: (String) -> Void
    @State private var scrolled = false

    var body: some View {
        let catalogue = model.catalogue
        Group {
            if let shelf = catalogue.shelf(slug) {
                page(shelf, all: catalogue.categories)
            } else {
                ContentUnavailableView("Nothing here yet", systemImage: "square.grid.2x2")
            }
        }
        .background(Theme.canvas)
        .navigationTitle(catalogue.shelf(slug)?.label ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(catalogue.shelf(slug)?.label ?? "")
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
        let style = card.coverStyle
        let look = card.coverLook
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(shelf, lead: top.first, mood: mood, style: style)
                    VStack(spacing: 0) {
                        ForEach(Array(top.enumerated()), id: \.element.id) { i, group in
                            bigRow(group, rank: i + 1, last: i == top.count - 1)
                        }
                    }
                    .padding(.horizontal, layout.margin)
                    .padding(.bottom, Theme.groupGap)
                    if !rest.isEmpty {
                        SectionHeader(title: "Popular").padding(.bottom, 4)
                        LazyVStack(spacing: 0) {
                            ForEach(Array(rest.enumerated()), id: \.element.id) { i, group in
                                let build = group.rowBuild
                                NavigationLink(value: AppRoute(groupKey: group.id, buildID: build.id)) {
                                    AppRow(iconURL: group.iconURL ?? build.iconURL, title: group.name,
                                           subtitle: group.variant(of: build) ?? build.version,
                                           rank: i + 4, showsSeparator: i < rest.count - 1) {
                                        RowGetButton(build: build)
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
                .background(alignment: .top) { wash(mood, style: style, look: look) }
            }
            .modifier(TitleOnScroll(show: $scrolled, threshold: 200, animation: nil))
            #if DEBUG
            .task {
                guard DiscoverLens.scrollToEnd else { return }
                DiscoverLens.scrollToEnd = false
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
    private func wash(_ mood: Mood, style: TintedCardStyle, look: LightCoverLook?) -> some View {
        let stops: [Gradient.Stop] = look == .darkObjects
            ? [.init(color: .black, location: 0), .init(color: .black, location: 0.48),
               .init(color: .clear, location: 0.62)]
            : [.init(color: .black, location: 0), .init(color: .black, location: 0.55),
               .init(color: .clear, location: 1)]
        return ZStack(alignment: .top) {
            if style.isLight {
                switch look ?? .brightPastel {
                case .cleanWhite:
                    washGradient(Theme.card)
                case .brightPastel:
                    ZStack(alignment: .top) {
                        washGradient(style.pastel(mood.lead.color, saturation: TintedCardStyle.pastelSaturation))
                        CoverSurface.radial(.white, strength: CoverSurface.highlightStrength,
                                            center: UnitPoint(x: 0.1, y: 0.42), radius: 360)
                        CoverSurface.radial(style.pastel(mood.far.color, saturation: TintedCardStyle.glowSaturation),
                                            strength: CoverSurface.farGlowStrength,
                                            center: UnitPoint(x: 0.95, y: 0.85), radius: 300)
                    }
                case .topWash:
                    ZStack(alignment: .top) {
                        Theme.card
                        LinearGradient(stops: [
                            .init(color: style.pastel(mood.lead.color, saturation: TintedCardStyle.washSaturation),
                                  location: 0.33),
                            .init(color: Theme.card, location: 0.49),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                case .darkObjects:
                    darkWash(mood)
                }
            } else {
                darkWash(mood)
            }
        }
        .frame(height: 900)
        .mask(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
        .offset(y: -300)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func washGradient(_ base: Color) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: base, location: 0),
            .init(color: base, location: 0.45),
            .init(color: base.opacity(0.6), location: 0.7),
            .init(color: base.opacity(0.2), location: 0.88),
            .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private func darkWash(_ mood: Mood) -> some View {
        ZStack(alignment: .top) {
            washGradient(mood.base.color)
            CoverSurface.radial(mood.lead.color, strength: 1, center: UnitPoint(x: 0.78, y: 0.42), radius: 360)
            CoverSurface.radial(mood.far.color, strength: 1, center: UnitPoint(x: 0.05, y: 0.8), radius: 300)
        }
    }

    private func hero(_ shelf: CategoryShelf, lead: AppGroup?, mood: Mood, style: TintedCardStyle) -> some View {
        let shadow = style.isLight ? Color.black.opacity(0.1) : mood.lead.color.opacity(0.6)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let lead {
                    AppIcon(url: lead.iconURL ?? lead.newest.iconURL, size: 128)
                        .shadow(color: shadow, radius: 30, y: 8)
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
                    .foregroundStyle(Color.primary.opacity(0.62))
                    .accessibilityLabel("\(shelf.count) apps")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, layout.margin)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .environment(\.colorScheme, style.scheme)
    }

    private func bigRow(_ group: AppGroup, rank: Int, last: Bool) -> some View {
        let build = group.rowBuild
        return NavigationLink(value: AppRoute(groupKey: group.id, buildID: build.id)) {
            HStack(spacing: 12) {
                AppIcon(url: group.iconURL ?? build.iconURL, size: 64)
                Text("\(rank)")
                    .font(.headline)
                    .monospacedDigit()
                    .frame(minWidth: 14)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(.body).lineLimit(1)
                        Text(group.variant(of: build) ?? build.version)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    RowGetButton(build: build)
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if !last { RowSeparator() }
                }
            }
            .frame(minHeight: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The next category as a small cover at the end of a category page. Tapping it moves Discover on too.
struct UpNextCard: View {
    @Environment(\.tintedCard) private var card
    let shelf: CategoryShelf
    let action: () -> Void

    var body: some View {
        let mood = MoodStore.shared.mood(shelf.id)
        let style = card.coverStyle
        let look = card.coverLook
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        let lead = look == .brightPastel ? UnitPoint(x: 0.1, y: 0) : UnitPoint(x: 0.85, y: 0.1)
        let far = look == .brightPastel ? UnitPoint(x: 1, y: 1) : UnitPoint(x: 0.1, y: 1)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Up next")
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.62))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(shelf.label)
                        .font(.title.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    Text(shelf.count, format: .number)
                        .font(.custom(Mono.regular, size: 17, relativeTo: .body))
                        .foregroundStyle(Color.primary.opacity(0.62))
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 96)
            .background {
                CoverSurface.backdrop(mood, card: style, lead: lead, leadRadius: 300, far: far, farRadius: 220)
                    .clipShape(shape)
            }
            .environment(\.colorScheme, style.scheme)
        }
        .buttonStyle(PressScale())
        .tintedCardEdge(shape)
        .accessibilityLabel("Up next, \(shelf.label), \(shelf.count) apps")
    }
}
