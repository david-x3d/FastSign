import SwiftUI
import UniformTypeIdentifiers

/// The sleeve the blank pass sits in on the empty sheet (cert-empty-r1 E2 "Either way", D "Sleeve").
/// Top left, neither way first by weight: ".p12 and .mobileprovision", "or", ".zip with both inside". At the foot,
/// the headline and my line. #202023, radius 26, a 28 pt thumb notch cut from the top centre so the pass shows
/// through, a soft shadow up onto the pass. At least 200 tall; it grows with the text (to AX sizes) so nothing clips.
struct CertSleeve: View {
    /// Files are being dragged over the sheet.
    var targeted = false

    static let spoken = "Add your cert files. A .p12 and .mobileprovision, or a .zip with both inside."
    static let fill = Color(red: 32 / 255, green: 32 / 255, blue: 35 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                (ext(".p12") + Text(" and ").foregroundStyle(.secondary) + ext(".mobileprovision"))
                Text("or")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                (ext(".zip") + Text(" with both inside").foregroundStyle(.secondary))
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add your cert files")
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                Text("Pick them all at once. FastSign will figure it out.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        // The first line sits under the notch's 28 pt depth, on the 8 pt grid.
        .padding(.top, 32)
        .padding([.horizontal, .bottom], Theme.margin)
        .frame(maxWidth: .infinity, minHeight: Pass.height, alignment: .topLeading)
        .background {
            ZStack {
                SleeveShape()
                    .fill(Self.fill)
                    .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: -8)
                if targeted { SleeveShape().fill(.white.opacity(0.06)) }
                SleeveShape()
                    .stroke(.white.opacity(targeted ? 0.4 : 0.1), lineWidth: targeted ? 1 : 0.5)
            }
            .animation(Theme.snappy, value: targeted)
        }
        .contentShape(SleeveShape())
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken)
    }

    /// File extensions in Mono, white (the rule: SF for words, Mono for extensions and numbers).
    private func ext(_ s: String) -> Text {
        Text(s).font(Mono.font(.subheadline)).foregroundStyle(.primary)
    }
}

/// A rounded card with a half circle cut from its top edge's centre.
struct SleeveShape: Shape {
    var radius: CGFloat = Pass.radius
    var notch: CGFloat = 28

    func path(in rect: CGRect) -> Path {
        let card = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        let cut = Path(ellipseIn: CGRect(x: rect.midX - notch, y: rect.minY - notch, width: notch * 2, height: notch * 2))
        return card.subtracting(cut)
    }
}

extension FileTypes {
    /// Add Certificate's one picker: anything a seller sends, loose or zipped, password notes, and folders.
    /// `.data` keeps every file pickable (a profile saved without its extension, .esigncert); the named types are
    /// listed so Files never greys them out. `.folder` lets a whole folder be picked.
    static var certificatePicker: [UTType] {
        var types: [UTType] = [.zip, .pkcs12, mobileProvision, .x509Certificate, .plainText]
        for ext in ["pfx", "pem", "cer", "der", "esigncert"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types + [.folder, .data]
    }
}

/// Certificate links in pasted text: anything with a scheme (feather://, fastsign://, https://), trimmed of the
/// brackets and quotes chat apps wrap them in. The engine decides which are certificates.
enum CertLinks {
    static func find(in text: String) -> [URL] {
        var out: [URL] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            let s = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]{}\"'`,;"))
            guard s.contains("://"), let url = URL(string: s), url.scheme != nil, !url.isFileURL,
                  !out.contains(url) else { continue }
            out.append(url)
        }
        return out
    }
}
