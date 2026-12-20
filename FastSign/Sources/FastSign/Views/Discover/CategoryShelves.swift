import SwiftUI

/// iPad, regular width: Discover's categories as shelves, without the thumb index. The sidebar names the categories, so here each one is a cover in its mood: name, count and its top three with Get. Two
/// across when there's room, one above another when there isn't. The phone keeps the thumb index.
struct CategoryShelves: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout

    var body: some View {
        let catalogue = model.catalogue
        let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.margin, alignment: .top),
                            count: layout.twoUp ? 2 : 1)
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Categories")
            LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.margin) {
                ForEach(catalogue.tabShelves) { shelf in
                    ShelfCover(shelf: shelf)
                }
            }
            .padding(.horizontal, layout.margin)
        }
        // The thumb index keeps the moods current on the phone; here the shelves do it.
        .task(id: catalogue.moodKey) { await catalogue.updateMoods() }
    }
}

/// One category's cover: the phone's cover without its tab, lit the same way from the top left.
private struct ShelfCover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tintedCard) private var card
    let shelf: CategoryShelf

    var body: some View {
        let mood = MoodStore.shared.mood(shelf.id)
        let loading = !model.catalogue.shelvesReady   // see ThumbIndex.cover
        let style = card.coverStyle
        let look = card.coverLook
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: CategoryRoute(slug: shelf.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label {
                        Text(shelf.label).font(.title2.bold()).foregroundStyle(.primary).lineLimit(1)
                    } icon: {
                        Image(systemName: shelf.symbol)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(look == .cleanWhite
                                ? card.pastel(mood.lead.color, saturation: TintedCardStyle.vividSaturation,
                                              brightness: TintedCardStyle.vividBrightness)
                                : Color.primary.opacity(0.62))
                    }
                    Spacer(minLength: 8)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(shelf.countText)
                            .font(.body)
                            .monospacedDigit()
                            .redacted(reason: loading ? .placeholder : [])
                        Image(systemName: "chevron.forward").font(.system(.footnote, weight: .semibold))
                    }
                    .foregroundStyle(Color.primary.opacity(0.62))
                    .fixedSize()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(shelf.label), \(shelf.count) apps")
            .padding(.top, 8)
            .padding(.bottom, 4)

            CoverRows(apps: model.catalogue.coverApps(in: shelf))
                .redacted(reason: loading ? .placeholder : [])
        }
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, 8)
        .background {
            CoverSurface.backdrop(mood, card: style,
                                  lead: UnitPoint(x: 0.12, y: 0), leadRadius: 420,
                                  far: UnitPoint(x: 1, y: 1), farRadius: 320)
                .animation(Theme.smooth, value: mood)
        }
        .clipShape(shape)
        .environment(\.colorScheme, style.scheme)
        .tintedCardEdge(shape)
    }
}
