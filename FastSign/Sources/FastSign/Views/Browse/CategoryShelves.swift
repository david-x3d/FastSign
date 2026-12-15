import SwiftUI

/// iPad, regular width: Browse's categories as shelves, without the thumb index (round 2, decision 1). The sidebar
/// names the categories, so here each one is a cover in its mood: name, count and its top three with Get. Two
/// across when there's room, one above another when there isn't. The phone keeps the thumb index.
struct CategoryShelves: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageLayout) private var layout

    var body: some View {
        let c = model.catalogue
        let shelves = c.tabShelves
        let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.margin, alignment: .top),
                            count: layout.twoUp ? 2 : 1)
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Categories")
            LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.margin) {
                ForEach(shelves) { shelf in
                    ShelfCover(shelf: shelf)
                }
            }
            .padding(.horizontal, layout.margin)
        }
        // The thumb index keeps the moods current on the phone; here the shelves do it.
        .task(id: moodKey(c)) { await updateMoods(c) }
    }

    private func moodKey(_ c: CatalogueStore) -> String {
        c.categories.map { s in s.id + ":" + c.apps(in: s, limit: 3).map { $0.iconURL?.absoluteString ?? "" }.joined(separator: ",") }
            .joined(separator: "|")
    }

    /// Only once the full catalogue is in, as on the phone: a partial catalogue's top three aren't the real ones.
    private func updateMoods(_ c: CatalogueStore) async {
        guard c.fullyLoaded else { return }
        for s in c.categories {
            await MoodStore.shared.update(slug: s.id, icons: c.apps(in: s, limit: 3).compactMap(\.iconURL))
        }
    }
}

/// One category's cover: the phone's cover without its tab, lit the same way from the top left.
private struct ShelfCover: View {
    @Environment(AppModel.self) private var model
    let shelf: CategoryShelf

    var body: some View {
        let mood = MoodStore.shared.mood(shelf.id)
        let apps = model.catalogue.apps(in: shelf, limit: 3)
        let loading = !model.catalogue.fullyLoaded
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: CategoryRoute(slug: shelf.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label {
                        Text(shelf.label).font(.title2.bold()).foregroundStyle(.white).lineLimit(1)
                    } icon: {
                        Image(systemName: shelf.symbol)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    Spacer(minLength: 8)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(shelf.count.formatted()) \(shelf.count == 1 ? "app" : "apps")")
                            .font(.body)
                            .monospacedDigit()
                            .redacted(reason: loading ? .placeholder : [])
                        Image(systemName: "chevron.forward").font(.system(.footnote, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.62))
                    .fixedSize()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(shelf.label), \(shelf.count) apps")
            .padding(.top, 8)
            .padding(.bottom, 4)

            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { i in
                    if i < apps.count {
                        row(apps[i], last: i == 2)
                    } else {
                        Color.clear.frame(height: ThumbMetrics.rowHeight)
                    }
                }
            }
            .redacted(reason: loading ? .placeholder : [])
        }
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, 8)
        .environment(\.colorScheme, .dark)
        .background {
            ZStack {
                mood.base.color
                CoverSurface.glowView(mood.lead, center: UnitPoint(x: 0.12, y: 0), radius: 420)
                CoverSurface.glowView(mood.far, center: UnitPoint(x: 1, y: 1), radius: 320)
            }
            .animation(Theme.smooth, value: mood)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func row(_ group: AppGroup, last: Bool) -> some View {
        let build = group.rowBuild
        return NavigationLink(value: AppRoute(groupKey: group.id, buildID: build.id)) {
            HStack(spacing: 12) {
                AppIcon(url: group.iconURL ?? build.iconURL, size: ThumbMetrics.rowIcon)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.name).font(.body).foregroundStyle(.white).lineLimit(1)
                        Text(group.variant(of: build) ?? build.version)
                            .font(.subheadline)
                            .foregroundStyle(Color.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    RowGetButton(build: build, onTint: true)
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if !last { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 0.5) }
                }
            }
            .frame(minHeight: ThumbMetrics.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
