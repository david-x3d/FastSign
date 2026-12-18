import SwiftUI

/// What the app page says about the app and this build: the App Store's first paragraph (or the repo's own text
/// for apps the App Store doesn't have) and the cleaned note for this build.
struct AppDescription: Equatable {
    var about: String?
    /// "From the App Store", or nil for a repo's own text.
    var aboutSource: String?
    var note: String?

    var isEmpty: Bool { (about ?? "").isEmpty && (note ?? "").isEmpty }
}

/// Three layouts while the owner picks one (DEBUG `-FSDescStyle a|b|c`); the release build uses `.headed`.
enum AppDescriptionStyle: String {
    /// Two headed sections, plain text on the page.
    case headed = "a"
    /// One card: about, a hairline, then this build.
    case card = "b"
    /// The build note right under the facts, About lower down like the App Store.
    case split = "c"

    static var current: AppDescriptionStyle {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "FSDescStyle"), let style = AppDescriptionStyle(rawValue: raw) {
            return style
        }
        #endif
        return .headed
    }
}

/// The about paragraph, clamped with a More that opens it in place.
private struct ClampedText: View {
    let text: String
    var lines = 4
    @State private var open = false
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.body)
                .lineLimit(open ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                // The whole text, measured unseen: More shows only when the clamp hides something.
                .background(alignment: .top) {
                    Text(text).font(.body).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                }
            if !open && full > shown + 1 {
                Button("More") { withAnimation(Theme.smooth) { open = true } }
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Both blocks, in the chosen layout. `part` lets the split layout place them apart.
struct AppDescriptionView: View {
    enum Part { case all, noteOnly, aboutOnly }

    let description: AppDescription
    var style: AppDescriptionStyle = .current
    var part: Part = .all
    @Environment(\.pageLayout) private var layout

    private var about: String? { description.about.flatMap { $0.isEmpty ? nil : $0 } }
    private var note: String? { description.note.flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
        switch style {
        case .headed: headed
        case .card: card
        case .split: split
        }
    }

    @ViewBuilder private var headed: some View {
        VStack(alignment: .leading, spacing: Theme.groupGap) {
            if let about {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "About", detail: description.aboutSource)
                    ClampedText(text: about).padding(.horizontal, layout.margin + 8)
                }
            }
            if let note {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "This build")
                    ClampedText(text: note, lines: 6).padding(.horizontal, layout.margin + 8)
                }
            }
        }
    }

    @ViewBuilder private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "About")
            VStack(alignment: .leading, spacing: 0) {
                if let about {
                    VStack(alignment: .leading, spacing: 8) {
                        ClampedText(text: about)
                        if let source = description.aboutSource {
                            Text(source).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(20)
                }
                if about != nil, note != nil { RowSeparator(leadingInset: 20) }
                if let note {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("This build").font(.headline)
                        ClampedText(text: note, lines: 6)
                    }
                    .padding(20)
                }
            }
            .cardBackground()
            .padding(.horizontal, layout.margin)
        }
    }

    @ViewBuilder private var split: some View {
        switch part {
        case .noteOnly:
            if let note {
                ClampedText(text: note, lines: 3)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, layout.margin + 8)
            }
        case .aboutOnly, .all:
            if let about {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "About", detail: description.aboutSource)
                    ClampedText(text: about, lines: 6).padding(.horizontal, layout.margin + 8)
                }
            }
        }
    }
}
