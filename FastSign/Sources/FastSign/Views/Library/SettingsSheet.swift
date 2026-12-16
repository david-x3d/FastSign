import SwiftUI

/// Library's gear: sources, appearance, install screen and about, in a medium sheet.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // Sources opens on Library's own stack, so its apps' Get and app pages work as anywhere else.
                    Button {
                        dismiss()
                        model.libraryPath.append(ListRoute.sources)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Sources").foregroundStyle(.primary)
                                Text(sourcesLine).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward")
                                .font(.system(.footnote, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint("Opens your sources")
                }
                Section {
                    Picker("Appearance", selection: Binding(get: { model.prefs.appearance },
                                                            set: { v in model.updatePrefs { $0.appearance = v } })) {
                        ForEach(Preferences.Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("Install screen", selection: Binding(get: { model.prefs.installStyle },
                                                                set: { v in model.updatePrefs { $0.installStyle = v } })) {
                        ForEach(Preferences.InstallStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                if model.selfUpdate.state != .unconfigured { updateSection }
                Section {
                    NavigationLink("About FastSign") { AboutView() }
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }
            }
            .listSectionSpacing(Theme.groupGap)
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(.secondary)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
            }
        }
        .tint(.primary)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.sheet)
        .task { await model.selfUpdate.refresh() }
        .alert(model.selfUpdate.blocked?.title ?? "", isPresented: Binding(get: { model.selfUpdate.blocked != nil },
                                                                         set: { if !$0 { model.selfUpdate.blocked = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.selfUpdate.blocked?.reason ?? "")
        }
    }

    /// E11: only when an update source is configured (none in release builds yet).
    private var updateSection: some View {
        let su = model.selfUpdate
        let available = if case .available = su.state { true } else { false }
        return Section {
            Button {
                switch model.prepareSelfUpdate() {
                case .ready(let request):
                    dismiss()
                    // The install screen is RootView's cover: let this sheet go first.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        model.start(request)
                    }
                case .blocked(let problem): su.blocked = problem
                case .noCertificate:
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        model.showCertificateSheet = true
                    }
                case .nothing: break
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update FastSign").foregroundStyle(available ? .primary : .secondary)
                        Text(su.line).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if su.state == .checking {
                        ProgressView()
                    } else if let figure = su.figure {
                        Text(figure).font(Mono.font(.body)).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .disabled(!available)
            .accessibilityHint(available ? "Signs the update with your certificate. FastSign closes to finish it." : "")
        } footer: {
            Text("FastSign signs the update on this \(Device.name) with your certificate, then closes to finish it. Your certificates and apps stay.")
        }
    }

    private var sourcesLine: String {
        let n = model.catalogue.sources.count
        return n == 0 ? "FastSign" : "FastSign and \(n) more"
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if let problem = model.selfCheckProblem {
                // C8: said once at launch too; kept here so it can be read again.
                Section {
                    Text(problem).font(.body).foregroundStyle(.secondary)
                } header: {
                    Text("This copy of FastSign")
                }
            }
            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(version).font(Mono.font(.body)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Link(destination: URL(string: "https://fastsign.dev")!) {
                    HStack {
                        Text("fastsign.dev").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            } footer: {
                // E11: docs/SELF-UPDATE.md has the whole story.
                Text("Apps are signed on this \(Device.name). Your certificate never leaves it. A new build of FastSign keeps your certificates and apps when it has the same bundle ID and team as this one.")
            }
        }
        .listSectionSpacing(Theme.groupGap)
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
