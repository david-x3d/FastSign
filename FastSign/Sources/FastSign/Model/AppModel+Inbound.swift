import Foundation

/// Files and links FastSign is opened with.
extension AppModel {
    func handle(url: URL) {
        if showEarlyAccess {
            // A sheet can't open over another: the note goes first, then the link carries on.
            showEarlyAccess = false
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                handle(url: url)
            }
            return
        }
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if FileTypes.appExtensions.contains(ext) {
                Task { await importIPA(url) }
            } else if FileTypes.certificateExtensions.contains(ext) {
                openCertificateFiles([url])
            } else {
                importError = "FastSign opens .ipa apps and certificate files (.zip, .p12, .mobileprovision)."
            }
            return
        }
        guard let scheme = url.scheme?.lowercased() else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } },
                               uniquingKeysWith: { first, _ in first })
        let host = url.host()?.lowercased() ?? ""
        switch scheme {
        case "fastsign", "altstore", "sidestore", "feather":
            // fastsign://import-certificate?p12=&mobileprovision=&password= (Feather's form; feather:// by paste only),
            // fastsign://source?url=..., altstore://source?url=..., feather://source/<url>
            if host == "import-certificate", CertificateLink.schemes.contains(scheme) {
                openCertificateLink(url)
            } else if ["source", "add-source", "addsource", "addrepo"].contains(host) || host.hasPrefix("addrepo=") {
                // Add Source checks the link and asks before adding anything (SourceLink reads every form).
                sourceLink = SourceLinkRequest(text: url.absoluteString)
            } else if host == "app", let id = query["bundleID"] ?? query["id"] {
                pendingAppBundleID = id
                tab = .browse
            }
        default:
            break
        }
    }

    /// Open IPA, Files, Safari, AirDrop and drops: the app page goes up at once in the current tab, as its loading
    /// skeleton, and fills in once the file is copied and read.
    func importIPA(_ url: URL) async {
        let key = UUID().uuidString
        imports[key] = .reading
        push(AppRoute(groupKey: "", local: key))
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let (local, inspection) = try await engine.importIPA(url)
            imports[key] = .ready(ImportedApp(local: local, inspection: inspection))
        } catch {
            failImport(key, error)
        }
    }

    /// A Library record's kept IPA (AppRoute(record:in:)), read again when its page opens.
    func readImport(_ key: String) async {
        guard imports[key] == nil else { return }
        guard let file = ImportedIPA.file(key) else {
            return failImport(key, EngineError(message: "This app's file is no longer on this \(Device.name). Open the IPA again."))
        }
        imports[key] = .reading
        do {
            imports[key] = .ready(ImportedApp(local: file, inspection: try await engine.inspect(file)))
        } catch {
            failImport(key, error)
        }
    }

    /// The page pops itself on `.failed`; the alert follows once it has gone. The engine's message already says
    /// the cause and what to do, so it stands alone.
    private func failImport(_ key: String, _ error: Error) {
        warn()
        imports[key] = .failed
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            imports[key] = nil
            importError = (error as NSError).localizedDescription
        }
    }
}
