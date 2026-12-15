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
                Section {
                    NavigationLink("About FastSign") { AboutView() }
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
