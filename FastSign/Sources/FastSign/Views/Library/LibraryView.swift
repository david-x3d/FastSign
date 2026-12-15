import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget: InstalledApp?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PageHeader(title: "Library")
                    apps
                        .padding(.bottom, Theme.groupGap)
                    certificate
                        .padding(.bottom, Theme.groupGap)
                    settings
                }
                .padding(.bottom, 24)
            }
            .background(Theme.canvas)
            .navigationTitle("Library")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { AppPageView(route: $0) }
            .navigationDestination(for: ListRoute.self) { list in
                switch list {
                case .sources: SourcesView()
                case .trending: TrendingListView()
                case .latest: LatestListView()
                }
            }
            .navigationDestination(for: String.self) { key in
                if key == "certificate" { CertificateScreen() }
            }
            .onAppear { model.refreshEngine() }
            .confirmationDialog("Remove from Library?", isPresented: Binding(get: { confirmForget != nil },
                                                                              set: { if !$0 { confirmForget = nil } }),
                                titleVisibility: .visible, presenting: confirmForget) { app in
                Button("Remove", role: .destructive) { model.removeRecord(app) }
            } message: { _ in
                Text("The app stays on your Home Screen.")
            }
        }
    }

    // MARK: Apps

    @ViewBuilder private var apps: some View {
        SectionHeader(title: "Apps").padding(.bottom, 4)
        if model.library.isEmpty {
            LibraryEmpty()
                .padding(.horizontal, Theme.margin)
                .padding(.top, 8)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(model.library.enumerated()), id: \.element.id) { i, app in
                    libraryRow(app, last: i == model.library.count - 1)
                }
            }
            .padding(.horizontal, Theme.margin)
        }
    }

    private func libraryRow(_ app: InstalledApp, last: Bool) -> some View {
        let update = model.update(for: app)
        let subtitle: String = {
            if let update {
                return model.updateKeepsData(app) ? "\(update.version), keeps your data" : update.version
            }
            return [app.variant, app.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        }()
        return NavigationLink(value: AppRoute(groupKey: app.originalBundleID.lowercased(), buildID: update?.id)) {
            AppRow(iconURL: app.iconURL, iconData: app.iconPNG, title: app.name,
                   subtitle: subtitle, showsSeparator: !last) {
                if let s = model.session(for: app.originalBundleID), s.isRunning {
                    LiveRing(session: s).frame(width: 74)
                } else if let update {
                    Button("Update") { model.get(update) }
                        .buttonStyle(RowButtonStyle())
                        .disabled(model.isBusy)
                } else {
                    Button("Open") { _ = model.engine.open(bundleID: app.installedBundleID) }
                        .buttonStyle(RowButtonStyle())
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove from Library", systemImage: "minus.circle", role: .destructive) { confirmForget = app }
        }
    }

    // MARK: Certificate

    @ViewBuilder private var certificate: some View {
        SectionHeader(title: "Certificate").padding(.bottom, 8)
        Group {
            if let c = model.activeCertificate {
                NavigationLink(value: "certificate") { CertificateCard(certificate: c, compact: true) }
                    .buttonStyle(PressScale())
            } else {
                HStack {
                    Text("None yet").foregroundStyle(.secondary)
                    Spacer()
                    Button("Add") { model.showCertificateSheet = true }
                        .buttonStyle(RowButtonStyle())
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 64)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }
        }
        .padding(.horizontal, Theme.margin)
    }

    // MARK: Settings (sources and appearance in one group)

    private var settings: some View {
        VStack(spacing: 0) {
            NavigationLink(value: ListRoute.sources) {
                HStack {
                    Text("Sources")
                    Spacer()
                    Text(Fmt.count(model.catalogue.sources.count + 1))
                        .font(Mono.font(.body))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 20)
            HStack {
                Text("Appearance")
                Spacer()
                Picker("Appearance", selection: Binding(get: { model.prefs.appearance },
                                                        set: { v in model.updatePrefs { $0.appearance = v } })) {
                    ForEach(Preferences.Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(.secondary)
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .frame(minHeight: 50)
            Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 20)
            HStack {
                Text("Install screen")
                Spacer()
                Picker("Install screen", selection: Binding(get: { model.prefs.installStyle },
                                                            set: { v in model.updatePrefs { $0.installStyle = v } })) {
                    ForEach(Preferences.InstallStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(.secondary)
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .frame(minHeight: 50)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .padding(.horizontal, Theme.margin)
    }
}

/// No apps yet: a quiet card with the mark, one line and the way to Browse. Same footprint as a short list,
/// so the page doesn't jump when the first app lands.
private struct LibraryEmpty: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("Apps you get appear here")
                .font(.headline)
            Button("Browse") { model.tab = .browse }
                .font(.subheadline.weight(.semibold))
                .glassAction()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FastSign")
                        Text("fastsign.dev").font(Mono.font(.subheadline)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Built in").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.catalogue.sources) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).lineLimit(1)
                        Text(s.url.host() ?? s.url.absoluteString)
                            .font(Mono.font(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { model.catalogue.removeSource(s) }
                    }
                }
                Button("Add Source") { adding = true }
            } footer: {
                Text("Any AltStore-format source.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Sources")
        .sheet(isPresented: $adding) { AddSourceSheet() }
        .refreshable { await model.catalogue.loadUserSources() }
    }
}
