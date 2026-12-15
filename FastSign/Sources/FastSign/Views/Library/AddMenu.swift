import SwiftUI

/// The "+" in Browse and Library: open an IPA, add a certificate, add a source.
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
            if style == .floating {
                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .glassCircle()
                    .accessibilityLabel("Add")
            } else {
                Image(systemName: "plus")
                    .accessibilityLabel("Add")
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
