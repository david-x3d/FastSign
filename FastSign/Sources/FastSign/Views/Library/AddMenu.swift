import SwiftUI

/// The "+" in Discover and Library: open an IPA, add a certificate, add a source.
struct AddMenu: View {
    enum Style { case toolbar, floating }
    var style: Style = .toolbar
    @Environment(AppModel.self) private var model
    @State private var pickingIPA = false
    @State private var addingSource = false

    var body: some View {
        Menu {
            Button("Open IPA", systemImage: "doc.badge.plus") { pickingIPA = true }
            Button("Add Certificate", systemImage: "checkmark.seal") { model.showCertificateSheet = true }
            Button("Add Source", systemImage: "plus.circle") { addingSource = true }
        } label: {
            let plus = Image(systemName: "plus").accessibilityLabel("Add")
            if style == .floating {
                plus
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    // As HeaderCircleButton: interactive glass can swallow the first tap.
                    .glassCircle(interactive: false)
                    .contentShape(Circle())
            } else {
                plus
            }
        }
        .fileImporter(isPresented: $pickingIPA, allowedContentTypes: [FileTypes.ipa]) { result in
            if case .success(let url) = result {
                Task { await model.importIPA(url) }
            }
        }
        .sheet(isPresented: $addingSource) {
            AddSourceSheet().padSheet()
        }
    }
}
