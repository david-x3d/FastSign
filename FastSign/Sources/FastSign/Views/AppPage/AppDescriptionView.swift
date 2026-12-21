import SwiftUI

/// What the app page says in its single Overview section: a unified FastSign overview when the feed provides one,
/// otherwise the app's description and this build's cleaned note merged cleanly into one block.
struct AppDescription: Equatable {
    var overview: String? = nil
    var about: String? = nil
    /// "From the App Store", or nil for FastSign's own or a repo's text.
    var aboutSource: String? = nil
    var note: String? = nil

    /// Single resolved Overview text shown on the app page.
    var text: String? {
        if let custom = Self.cleaned(overview) { return custom }
        let base = Self.cleaned(about)
        let extra = Self.cleaned(note)
        switch (base, extra) {
        case let (a?, b?):
            if a.caseInsensitiveCompare(b) == .orderedSame || a.localizedCaseInsensitiveContains(b) { return a }
            if b.localizedCaseInsensitiveContains(a) { return b }
            return "\(a)\n\n\(b)"
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    /// Attribution label beside Overview; suppressed whenever a unified custom overview is active.
    var sourceLabel: String? {
        guard Self.cleaned(overview) == nil, Self.cleaned(about) != nil else { return nil }
        return Self.cleaned(aboutSource)
    }

    var isEmpty: Bool { text == nil }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// The overview paragraph, clamped with a More that opens it in place.
private struct ClampedText: View {
    let text: String
    var lines = 5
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

/// Single Overview section, plain text on the page.
struct AppDescriptionView: View {
    let description: AppDescription
    @Environment(\.pageLayout) private var layout

    var body: some View {
        if let text = description.text {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Overview")
                ClampedText(text: text).padding(.horizontal, layout.margin + 8)
            }
        }
    }
}
