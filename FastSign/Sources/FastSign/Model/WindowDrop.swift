import SwiftUI
import UniformTypeIdentifiers

/// On iPad you can drop files anywhere. Does the same as opening them from Files.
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
    /// An .ipa is also a .zip, so list both. The rest is for certificates.
    static var types: [UTType] {
        FileTypes.apps + [.zip, .pkcs12, FileTypes.mobileProvision, .x509Certificate]
            + ["pem", "esigncert"].compactMap { UTType(filenameExtension: $0) }
    }

    @MainActor
    static func receive(_ providers: [NSItemProvider], into model: AppModel) -> Bool {
        let wanted = providers.filter { provider in
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !wanted.isEmpty else { return false }
        // We can only read a dropped file in here, so make a copy.
        CertStaging.stage(wanted) { files in
            Task { @MainActor in model.receiveDropped(files) }
        }
        return true
    }
}

extension AppModel {
    /// A .p12 and its profile usually get dropped together, so hand them over together. Apps go one at a time. If it's
    /// anything else, say we can't open it.
    func receiveDropped(_ files: [StagedFile]) {
        let certs = files.filter { FileTypes.certificateExtensions.contains($0.ext) }
        let apps = files.filter { FileTypes.appExtensions.contains($0.ext) }
        if !certs.isEmpty {
            openCertificateFiles(certs.map(\.url))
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
