import SwiftUI
import UniformTypeIdentifiers

/// iPad: the whole window takes dropped files. One handler for .ipa, .zip, .p12 and
/// .mobileprovision, routed the way opening the same files from Files is: an app goes to the import inspector,
/// certificate files go to Add Certificate (or into it, when it's already open). iPhone: no window drop.
struct WindowDrop: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if Device.isPad {
            content.onDrop(of: DroppedFiles.types, isTargeted: nil) { providers in
                DroppedFiles.receive(providers, into: model)
            }
        } else {
            content
        }
    }
}

enum DroppedFiles {
    /// .ipa conforms to .zip in our type declarations; both are listed so either identification is taken. The
    /// rest are the other certificate files opening accepts (.pem, .cer, ESign's .esigncert).
    static var types: [UTType] {
        [FileTypes.ipa, .zip, .pkcs12, FileTypes.mobileProvision, .x509Certificate]
            + ["pem", "esigncert"].compactMap { UTType(filenameExtension: $0) }
    }

    @MainActor
    static func receive(_ providers: [NSItemProvider], into model: AppModel) -> Bool {
        let wanted = providers.filter { provider in
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !wanted.isEmpty else { return false }
        // A dragged file is only readable inside its provider's callback, so each is copied there first
        // (into Add Certificate's own staging folder, which it clears when it closes).
        CertStaging.stage(wanted) { files in
            Task { @MainActor in model.receiveDropped(files) }
        }
        return true
    }
}

extension AppModel {
    /// Dropped files, routed as `handle(url:)` routes opened ones. Certificate files arrive together, so a .p12
    /// and its profile dropped as a pair reach Add Certificate as one intake. An app goes to the import flow
    /// (one at a time, as opening does). Anything else gets the same "Couldn't open that" as opening it would.
    func receiveDropped(_ files: [StagedFile]) {
        let certs = files.filter { FileTypes.certificateExtensions.contains($0.ext) }
        let apps = files.filter { FileTypes.appExtensions.contains($0.ext) }
        if !certs.isEmpty {
            let urls = certs.map(\.url)
            if certificateImportOpen { incomingCertificateFiles.append(contentsOf: urls) } else { inbound = .certificate(files: urls) }
            CertStaging.remove(apps)
        } else if let app = apps.first {
            Task {
                await importIPA(app.url)
                // The engine keeps its own copy; ours (and any other apps dropped with it) can go.
                CertStaging.remove(apps)
            }
        } else if let other = files.first {
            handle(url: other.url)
            CertStaging.remove(files)
        } else {
            importError = "That file couldn't be read. Drop it again, or open it from Files."
        }
    }
}
