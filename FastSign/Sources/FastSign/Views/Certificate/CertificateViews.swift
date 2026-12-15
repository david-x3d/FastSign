import SwiftUI
import UniformTypeIdentifiers

extension Certificate.Kind {
    var title: String {
        switch self {
        case .development: "Development"
        case .adHoc: "Ad hoc"
        case .enterprise: "Enterprise"
        case .appStore: "App Store"
        case .unknown: "Unknown"
        }
    }
    var needsDeveloperMode: Bool { self == .development || self == .adHoc }
}

/// Certificate status in words. No header pill: this lives in Library and on its own screens.
/// Compact (Library): name, type, days left, and a line only when something is wrong.
struct CertificateCard: View {
    let certificate: Certificate
    var compact = false

    var body: some View {
        let days = Fmt.days(until: certificate.expires)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(certificate.teamName.isEmpty ? certificate.name : certificate.teamName)
                        .font(.headline)
                        .lineLimit(1)
                    if compact {
                        Text(certificate.kind.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(certificate.teamID)
                            .font(Mono.font(.subheadline))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(days)")
                        .font(.custom(Mono.regular, size: 34, relativeTo: .largeTitle))
                        .contentTransition(.numericText(value: Double(days)))
                    Text(days == 1 ? "day left" : "days left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }

            if compact {
                if let problem {
                    Label(problem, systemImage: "xmark.octagon.fill")
                        .font(.subheadline)
                        .foregroundStyle(Theme.failure)
                        .padding(.top, 12)
                }
            } else {
                VStack(spacing: 0) {
                    LeaderRow(label: "Type", value: certificate.kind.title)
                    LeaderRow(label: "This iPhone", value: deviceValue) {
                        if certificate.includesThisDevice == true {
                            Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                        } else if certificate.includesThisDevice == false {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.failure)
                        }
                    }
                    LeaderRow(label: "Status", value: statusValue) {
                        if certificate.revoked == true {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.failure)
                        } else if certificate.revoked == false {
                            Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                        }
                    }
                }
                .padding(.top, 8)
                if certificate.revoked == true {
                    Text("Revoked by Apple. Apps signed with it, FastSign included, stop opening. Get a new one from whoever issued it.")
                        .font(.footnote)
                        .foregroundStyle(Theme.failure)
                        .padding(.top, 6)
                } else if certificate.kind.needsDeveloperMode {
                    Text("Needs Developer Mode (Settings, Privacy & Security).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
            }
        }
        .padding(20)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// The one thing worth flagging in Library, if any.
    private var problem: String? {
        if certificate.revoked == true { return "Revoked" }
        if certificate.includesThisDevice == false { return "This iPhone isn't in the profile" }
        return nil
    }

    private var deviceValue: String {
        switch certificate.includesThisDevice {
        case true?: "Works"
        case false?: "Not registered"
        case nil: "Can't tell"
        }
    }

    private var statusValue: String {
        switch certificate.revoked {
        case true?: "Revoked"
        case false?:
            if let at = certificate.checkedAt {
                "Valid, " + at.formatted(.relative(presentation: .named))
            } else { "Valid" }
        case nil: "Not checked"
        }
    }
}

// MARK: - Import

/// Import a certificate: a .zip, or a .p12 plus a .mobileprovision. Password only when the engine asks.
struct CertificateImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialFiles: [URL]
    var onDone: (() -> Void)? = nil

    @State private var files: [URL] = []
    @State private var picking = false
    @State private var needsPassword = false
    @State private var password = ""
    @State private var working = false
    @State private var message: String?
    @State private var imported: Certificate?
    @FocusState private var passwordFocused: Bool
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            hero
            VStack(spacing: 12) {
                if let imported {
                    CertificateCard(certificate: imported)
                        .transition(.opacity.combined(with: .scale(0.96)))
                } else {
                    if !files.isEmpty { fileList.transition(.opacity) }
                    if needsPassword { passwordField.transition(.opacity) }
                    if let message {
                        Text(message).font(.subheadline).foregroundStyle(Theme.failure)
                            .multilineTextAlignment(.center)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.top, 28)
            Spacer(minLength: 24)
            if imported == nil && files.isEmpty {
                Label("Stays on this iPhone", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 14)
            }
            bottomButton
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .presentationDetents([.medium, .large], selection: $detent)
        .animation(Theme.smooth, value: needsPassword)
        .animation(Theme.smooth, value: imported)
        .animation(Theme.smooth, value: files)
        .animation(Theme.smooth, value: message)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if imported == nil { Button("Cancel") { finish() } }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: FileTypes.certificateFiles + [.data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                merge(urls)
                Task { await run() }
            }
        }
        .onAppear {
            if files.isEmpty, !initialFiles.isEmpty {
                merge(initialFiles)
                Task { await run() }
            }
        }
        .sensoryFeedback(.success, trigger: imported)
        .sensoryFeedback(trigger: message) { _, new in new == nil ? nil : .error }
    }

    /// One calm mark and two lines; the symbol settles into a filled seal once the certificate is in.
    private var hero: some View {
        VStack(spacing: 14) {
            Image(systemName: imported == nil ? "checkmark.seal" : "checkmark.seal.fill")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(imported == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.limeText))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 84, height: 84)
                .background(Theme.card, in: Circle())
                .padding(.bottom, 6)
            Text(imported == nil ? (needsPassword ? "Unlock Certificate" : "Add Certificate") : "Certificate Added")
                .font(.title2.bold())
                .contentTransition(.opacity)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: 320)
    }

    private var subtitle: String {
        if imported != nil { return "Ready to sign apps." }
        if needsPassword { return "Enter the .p12 password." }
        return "A .zip, or a .p12 with its .mobileprovision."
    }

    @ViewBuilder private var bottomButton: some View {
        if imported != nil {
            PrimaryButton(title: "Done") { finish() }
        } else if files.isEmpty || !needsPassword {
            PrimaryButton(title: files.isEmpty ? "Choose Files" : "Add Files") { picking = true }
        } else {
            PrimaryButton(title: working ? "Checking" : "Unlock", enabled: !password.isEmpty && !working) {
                Task { await run() }
            }
        }
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            ForEach(Array(files.enumerated()), id: \.element) { i, url in
                if i > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 52) }
                HStack(spacing: 12) {
                    Image(systemName: icon(for: url)).foregroundStyle(.secondary).frame(width: 24)
                    Text(url.lastPathComponent).font(.body).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if working { ProgressView().controlSize(.small) }
                }
                .frame(minHeight: 52)
                .padding(.horizontal, 16)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var passwordField: some View {
        SecureField("Password", text: $password)
            .textContentType(.password)
            .focused($passwordFocused)
            .submitLabel(.go)
            .onSubmit { Task { await run() } }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onAppear { passwordFocused = true }
    }

    private func icon(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "zip": "doc.zipper"
        case "mobileprovision": "doc.text"
        default: "key"
        }
    }

    private func merge(_ urls: [URL]) {
        for u in urls where !files.contains(u) { files.append(u) }
    }

    private func run() async {
        guard !files.isEmpty, !working else { return }
        working = true
        message = nil
        let scoped = files.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer {
            for (u, ok) in scoped where ok { u.stopAccessingSecurityScopedResource() }
            working = false
        }
        do {
            let cert = try await model.importCertificate(files: files, password: needsPassword ? password : nil)
            withAnimation(Theme.smooth) { imported = cert; detent = .large }
        } catch let e as CertificateImportError {
            switch e {
            case .needsPassword:
                needsPassword = true
            case .wrongPassword:
                needsPassword = true
                message = "That password didn't unlock it."
                password = ""
            case .missingFiles(let what):
                message = what
            case .invalid(let why):
                message = why
                files = []
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func finish() {
        if let onDone { onDone() } else { dismiss() }
    }
}

// MARK: - First launch

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false

    var body: some View {
        NavigationStack {
            if importing {
                CertificateImportView(initialFiles: []) {
                    if model.activeCertificate != nil { model.showOnboarding = false } else { importing = false }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer()
                    Text("[ ] * [ ]")
                        .font(.custom(Mono.medium, size: 28))
                        .foregroundStyle(Theme.limeText)
                        .accessibilityHidden(true)
                        .padding(.bottom, 24)
                    Text("Get any app on this iPhone")
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Signed with your own developer certificate, right here on the phone.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                    Spacer()
                    PrimaryButton(title: "Add Certificate") { withAnimation(Theme.smooth) { importing = true } }
                    Button("Browse First") { model.skipCertificate() }
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .background(Theme.canvas)
            }
        }
    }
}

// MARK: - Certificate screen (Library)

struct CertificateScreen: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false
    @State private var confirmRemove: Certificate?

    var body: some View {
        List {
            if let active = model.activeCertificate {
                Section {
                    CertificateCard(certificate: active)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section {
                    Button {
                        checking = true
                        Task { await model.checkRevocation(); checking = false }
                    } label: {
                        HStack {
                            Text("Check with Apple")
                            Spacer()
                            if checking { ProgressView() }
                        }
                    }
                    .disabled(checking)
                } footer: {
                    Text(active.name).font(Mono.font(.footnote))
                }
            }
            let others = model.certificates.filter { $0.id != model.activeCertificate?.id }
            if !others.isEmpty {
                Section("Other certificates") {
                    ForEach(others) { c in
                        Button { model.setActive(c) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.teamName.isEmpty ? c.name : c.teamName).foregroundStyle(.primary)
                                    Text("\(c.kind.title), \(Fmt.days(until: c.expires)) days")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Use").foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { confirmRemove = c } }
                    }
                }
            }
            Section {
                Button("Add Certificate") { model.showCertificateSheet = true }
                if let active = model.activeCertificate {
                    Button("Remove This Certificate", role: .destructive) { confirmRemove = active }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Certificate")
        .confirmationDialog("Remove this certificate?", isPresented: Binding(get: { confirmRemove != nil },
                                                                            set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { c in
            Button("Remove", role: .destructive) { model.remove(c) }
        } message: { _ in
            Text("Apps already installed keep working until it expires. You'll need it again to update them.")
        }
    }
}
