import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget: InstalledApp?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    apps
                        .padding(.bottom, Theme.groupGap)
                    certificate
                        .padding(.bottom, Theme.groupGap)
                    sources
                        .padding(.bottom, Theme.groupGap)
                    settings
                }
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.canvas)
            .navigationTitle("Library")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { AddMenu() } }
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
                Text("This only removes FastSign's record. Delete the app itself from the Home Screen.")
            }
        }
    }

    // MARK: Apps

    @ViewBuilder private var apps: some View {
        SectionHeader(title: "Apps").padding(.bottom, 4)
        if model.library.isEmpty {
            Text("Apps you get with FastSign show up here, with updates from every source.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.margin)
                .padding(.top, 4)
        } else {
            VStack(spacing: 0) {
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
                return model.updateKeepsData(app) ? "\(update.version) available, keeps your data" : "\(update.version) available"
            }
            return [app.variant, app.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        }()
        return NavigationLink(value: AppRoute(groupKey: app.originalBundleID.lowercased(), buildID: update?.id)) {
            AppRow(iconURL: app.iconURL, iconData: app.iconPNG, title: app.name + (app.secondCopy ? " 2" : ""),
                   subtitle: subtitle, showsSeparator: !last) {
                if let s = model.session(for: app.originalBundleID), s.isRunning {
                    ProgressRing(progress: s.progress).frame(width: 74)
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
        NavigationLink(value: "certificate") { SectionHeader(title: "Certificate", chevron: true) }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
        if let c = model.activeCertificate {
            NavigationLink(value: "certificate") { CertificateCard(certificate: c) }
                .buttonStyle(PressScale())
                .padding(.horizontal, Theme.margin)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add your certificate to install apps. It stays on this iPhone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Add Certificate") { model.showCertificateSheet = true }
                    .buttonStyle(RowButtonStyle())
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .padding(.horizontal, Theme.margin)
        }
    }

    // MARK: Sources

    @ViewBuilder private var sources: some View {
        NavigationLink(value: ListRoute.sources) { SectionHeader(title: "Sources", chevron: true) }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
        VStack(spacing: 0) {
            sourceRow(name: "FastSign", detail: model.catalogue.fullyLoaded ? "\(Fmt.count(model.catalogue.fastSignAppCount)) apps" : "",
                      last: model.catalogue.sources.isEmpty)
            ForEach(Array(model.catalogue.sources.enumerated()), id: \.element.id) { i, s in
                sourceRow(name: s.name, detail: "\(Fmt.count(s.appCount)) apps", last: i == model.catalogue.sources.count - 1)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .padding(.horizontal, Theme.margin)
    }

    private func sourceRow(name: String, detail: String, last: Bool) -> some View {
        HStack {
            Text(name).lineLimit(1)
            Spacer()
            Text(detail).font(Mono.font(.body)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 50)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 20) }
        }
    }

    // MARK: Settings

    @ViewBuilder private var settings: some View {
        SectionHeader(title: "Appearance").padding(.bottom, 8)
        Picker("Appearance", selection: Binding(get: { model.prefs.appearance },
                                                set: { v in model.updatePrefs { $0.appearance = v } })) {
            ForEach(Preferences.Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, Theme.margin)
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
                Text("Any AltStore-format source. Builds are grouped with FastSign's by bundle ID, so updates come from wherever is newest.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Sources")
        .sheet(isPresented: $adding) { AddSourceSheet() }
        .refreshable { await model.catalogue.loadUserSources() }
    }
}
