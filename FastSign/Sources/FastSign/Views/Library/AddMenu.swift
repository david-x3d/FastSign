import SwiftUI

/// The "+" in Browse and Library: open an IPA, add a certificate, add a source.
struct AddMenu: View {
    @Environment(AppModel.self) private var model
    @State private var pickingIPA = false
    @State private var addingSource = false

    var body: some View {
        Menu {
            Button("Open an IPA", systemImage: "doc.badge.plus") { pickingIPA = true }
            Button("Add Certificate", systemImage: "checkmark.seal") { model.showCertificateSheet = true }
            Button("Add Source", systemImage: "plus.circle") { addingSource = true }
        } label: {
            Image(systemName: "plus")
                .accessibilityLabel("Add")
        }
        .fileImporter(isPresented: $pickingIPA, allowedContentTypes: [FileTypes.ipa]) { result in
            if case .success(let url) = result {
                Task { await model.importIPA(url) }
            }
        }
        .sheet(isPresented: $addingSource) {
            AddSourceSheet()
        }
    }
}

struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?
    @State private var adding = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/repo.json", text: $text)
                        .font(Mono.font(.body))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(add)
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(Theme.failure)
                    } else {
                        Text("Any AltStore-format source. Its apps show up in Search and in each app's builds.")
                    }
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if adding { ProgressView() } else {
                        Button("Add", action: add).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func add() {
        guard !adding else { return }
        adding = true
        error = nil
        Task {
            do {
                try await model.catalogue.addSource(text)
                dismiss()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't load that source."
            }
            adding = false
        }
    }
}
