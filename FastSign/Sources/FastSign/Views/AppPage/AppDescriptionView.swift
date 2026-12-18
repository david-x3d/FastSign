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

/// About, then This build: headed sections, plain text on the page.
struct AppDescriptionView: View {
    let description: AppDescription
    @Environment(\.pageLayout) private var layout

    private var about: String? { description.about.flatMap { $0.isEmpty ? nil : $0 } }
    private var note: String? { description.note.flatMap { $0.isEmpty ? nil : $0 } }

    var body: some View {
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
}
