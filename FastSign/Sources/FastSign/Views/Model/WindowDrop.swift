import SwiftUI
import UniformTypeIdentifiers

/// iPad: the whole window takes dropped files (round 2, decision 4). One handler for .ipa, .zip, .p12 and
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

    static let certificateExtensions: Set<String> = ["zip", "p12", "pfx", "mobileprovision", "esigncert", "pem", "cer"]
    static let appExtensions: Set<String> = ["ipa", "tipa"]

    @MainActor
    static func receive(_ providers: [NSItemProvider], into model: AppModel) -> Bool {
        let wanted = providers.filter { p in types.contains { p.hasItemConformingToTypeIdentifier($0.identifier) } }
        guard !wanted.isEmpty else { return false }
        // A dragged file is only readable inside its provider's callback, so each is copied there first
        // (into Add Certificate's own staging folder, which it clears when it closes).
        let collector = Collector(expected: wanted.count) { files in
            Task { @MainActor in model.receiveDropped(files) }
        }
        for p in wanted { CertStaging.stage(p) { collector.add($0) } }
        return true
    }

    /// Gathers the staged copies from several providers, then hands them over once.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [StagedFile] = []
        private var remaining: Int
        private let done: @Sendable ([StagedFile]) -> Void

        init(expected: Int, done: @escaping @Sendable ([StagedFile]) -> Void) {
            remaining = expected
            self.done = done
        }

        func add(_ file: StagedFile?) {
            lock.lock()
            if let file { files.append(file) }
            remaining -= 1
            let finished = remaining == 0 ? files : nil
            lock.unlock()
            if let finished { done(finished) }
        }
    }
}

extension AppModel {
    /// Dropped files, routed as `handle(url:)` routes opened ones. Certificate files arrive together, so a .p12
    /// and its profile dropped as a pair reach Add Certificate as one intake. An app goes to the import flow
    /// (one at a time, as opening does). Anything else gets the same "Couldn't open that" as opening it would.
    func receiveDropped(_ files: [StagedFile]) {
        let certs = files.filter { DroppedFiles.certificateExtensions.contains($0.ext) }
        let apps = files.filter { DroppedFiles.appExtensions.contains($0.ext) }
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
