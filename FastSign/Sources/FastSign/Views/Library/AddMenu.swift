import SwiftUI

/// The "+" in Discover and Library: open an IPA, add a certificate, add a source.
struct AddMenu: View {
    enum Style { case toolbar, floating }
    var style: Style = .toolbar
    @Environment(AppModel.self) private var model
    @ViewState private var pickingIPA = false
    @ViewState private var addingSource = false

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
        .filePicker(isPresented: $pickingIPA, types: FileTypes.appPicker) { urls in
            guard let url = urls.first else { return }
            Task { await model.importIPA(url) }
        }
        .sheet(isPresented: $addingSource) {
            AddSourceSheet().padSheet()
        }
    }
}
