import SwiftUI
import UniformTypeIdentifiers

/// The sleeve around the empty pass. Says what you need: a .p12 and a .mobileprovision, or a .zip with both. Grows with
/// the text.
struct CertSleeve: View {
    /// Files are being dragged over the sheet.
    var targeted = false

    static let spoken = "Add your cert files. A .p12 and .mobileprovision, or a .zip with both inside."
    private static let fill = Color(red: 32 / 255, green: 32 / 255, blue: 35 / 255)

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

    /// File extensions in Mono: SF for words, Mono for extensions and numbers.
    private func ext(_ name: String) -> Text {
        Text(name).font(Mono.font(.subheadline)).foregroundStyle(.primary)
    }
}

/// A rounded card with a half circle cut from its top edge's centre.
struct SleeveShape: Shape {
    private let radius = Pass.radius
    private let notch: CGFloat = 28

    func path(in rect: CGRect) -> Path {
        let card = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        let cut = Path(ellipseIn: CGRect(x: rect.midX - notch, y: rect.minY - notch, width: notch * 2, height: notch * 2))
        return card.subtracting(cut)
    }
}

extension FileTypes {
    /// What you can pick. Everything, really, because some people save profiles without the ending. The others are in
    /// here so Files doesn't grey them out. No folders though, the picker can't copy those.
    static var certificatePicker: [UTType] {
        var types: [UTType] = [.zip, .pkcs12, mobileProvision, .x509Certificate, .plainText]
        for ext in ["pfx", "pem", "cer", "der", "esigncert"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types + [.data]
    }
}

/// Finds links in pasted text, without the brackets and quotes some chat apps put around them. The engine works out
/// what they are.
enum CertLinks {
    static func find(in text: String) -> [URL] {
        var links: [URL] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]{}\"'`,;"))
            guard candidate.contains("://"), let url = URL(string: candidate), url.scheme != nil, !url.isFileURL,
                  !links.contains(url) else { continue }
            links.append(url)
        }
        return links
    }
}
