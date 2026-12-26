import SwiftUI

/// The Overview text. Either we wrote one, or it's the app's description with the uploader's note under it.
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

    var isEmpty: Bool { text == nil }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
