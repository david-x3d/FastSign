import SwiftUI

/// "Choose a build" (2026-12-20): every flavour as a small print, stacked so each
/// tucks under the next. Only facts every build has: its name and version, the tweaks it carries (or the app
/// version and date when it has none), how many versions exist, and whether this iPhone can run it.
/// Tapping a print picks it at once; Versions opens that flavour's uploads.
struct ConfigurePicker: View {
    let ctx: AppPageContext
    let choices: ConfigureChoices
    let tint: Color
    @State private var path: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Choose a build").font(.system(size: 28, weight: .bold))
                        Spacer()
                        closeButton
                    }
                    .padding(.top, 22)
                    .padding(.bottom, 18)
                    let current = choices.currentFlavour?.id
                    VStack(spacing: -ConfigurePickerCard.tuck) {
                        ForEach(Array(choices.flavours.enumerated()), id: \.element.id) { i, flavour in
                            ConfigurePickerCard(ctx: ctx, flavour: flavour, tint: tint, selected: flavour.id == current,
                                                last: i == choices.flavours.count - 1,
                                                pick: { pick(flavour.preferred.build) },
                                                versions: { path.append(flavour.id) })
                                .zIndex(Double(i))
                                .id(flavour.id)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.never)
            .onAppear {
                if let i = choices.flavours.firstIndex(where: { $0.id == choices.currentFlavour?.id }), i > 4 {
                    proxy.scrollTo(choices.flavours[i].id, anchor: .center)
                }
            }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let flavour = choices.flavours.first(where: { $0.id == id }) {
                    ConfigureVersions(ctx: ctx, flavour: flavour, tint: tint, pick: pick, back: { path.removeLast() })
                }
            }
            .background(ConfigureSheetBackground(tint: tint))
        }
        #if DEBUG
        .task {
            if UserDefaults.standard.integer(forKey: "FSPicker") == 2, let id = choices.flavours.first(where: { $0.editions.count > 1 })?.id {
                try? await Task.sleep(for: .seconds(1)); path = [id]
            }
        }
        #endif
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(30)
        .presentationBackground { ConfigureSheetBackground(tint: tint) }
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.1), in: Circle())
        }
        .accessibilityLabel("Close")
    }

    private func pick(_ build: CatalogueBuild) {
        ctx.select(build)
        dismiss()
    }
}

// MARK: - One flavour

private struct ConfigurePickerCard: View {
    static let tuck: CGFloat = 14
    let ctx: AppPageContext
    let flavour: ConfigureChoices.Flavour
    let tint: Color
    let selected: Bool
    let last: Bool
    var pick: () -> Void
    var versions: () -> Void

    var body: some View {
        let build = flavour.preferred.build
        let runs = flavour.editions.contains { AppGroup.runsHere($0.build) }
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: last ? 18 : 0,
                                           bottomTrailingRadius: last ? 18 : 0, topTrailingRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: pick) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(flavour.name)
                            .font(.system(size: 20, weight: .semibold))
                            .lineLimit(1)
                        if let version = flavour.version {
                            Text(version)
                                .font(.custom(Mono.regular, size: 15, relativeTo: .body))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(ConfigureColour.lift(tint, 0.5))
                        }
                        Spacer(minLength: 0)
                    }
                    Text(subline(build, runs: runs))
                        .font(.subheadline)
                        .foregroundStyle(runs ? .white.opacity(0.62) : Theme.caution.opacity(0.9))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, selected ? 12 : 14 + (last ? 0 : Self.tuck))
                .contentShape(Rectangle())
            }
            .buttonStyle(ConfigureCardPress())

            if selected {
                Rectangle().fill(.white.opacity(0.13)).frame(height: 0.5).padding(.horizontal, 16)
                HStack(spacing: 6) {
                    footer(build)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if flavour.editions.count > 1 {
                        Button(action: versions) {
                            HStack(spacing: 3) {
                                Text("\(flavour.editions.count) versions")
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ConfigureColour.lift(tint, 0.5))
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8 + (last ? 0 : Self.tuck))
            }
        }
        .background {
            ZStack {
                Color(red: 0.085, green: 0.085, blue: 0.095)
                LinearGradient(colors: [tint.opacity(selected ? 0.34 : 0.13), tint.opacity(selected ? 0.08 : 0.02)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .leading, endPoint: .trailing)
                Color.clear.overlay(alignment: .topTrailing) {
                    ConfigureEtch(colour: ConfigureColour.lift(tint, 0.45), strength: selected ? 0.42 : 0)
                        .frame(width: 139, height: 129)
                        .offset(x: 30, y: -26)
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.4), radius: 6, y: -2)
        }
        .overlay {
            shape.stroke(LinearGradient(colors: [.white.opacity(selected ? 0.2 : 0.13), .white.opacity(0.02)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
        .opacity(runs ? 1 : 0.7)
        .animation(Theme.smooth, value: selected)
    }

    /// The tweaks it carries; with none, what it is and when it arrived.
    private func subline(_ build: CatalogueBuild, runs: Bool) -> String {
        if !runs, let os = build.minOS { return "Needs iOS \(ConfigurePrint.short(os)) or later" }
        let n = BuildTweaks(build).shown.count
        let what = n == 0 ? "\(ctx.group.name) \(build.version)" : n == 1 ? "1 tweak" : "\(n) tweaks"
        let source = ConfigureChoices.source(build)
        return [what, source.isEmpty ? nil : source, Fmt.age(build.date)].compactMap { $0 }.joined(separator: " · ")
    }

    private func footer(_ build: CatalogueBuild) -> Text {
        let size = build.size.flatMap { $0 > 0 ? Fmt.size($0) : nil }
        let os = build.minOS.flatMap { $0.isEmpty ? nil : "Needs iOS \(ConfigurePrint.short($0))+" }
        return Text([size, os].compactMap { $0 }.joined(separator: "  ·  "))
    }
}

private struct ConfigureCardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - A flavour's versions

private struct ConfigureVersions: View {
    let ctx: AppPageContext
    let flavour: ConfigureChoices.Flavour
    let tint: Color
    var pick: (CatalogueBuild) -> Void
    var back: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Text("Versions").font(.headline)
                    HStack {
                        Button(action: back) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                                Text("Builds")
                            }
                            .foregroundStyle(ConfigureColour.lift(tint, 0.5))
                        }
                        Spacer()
                    }
                }
                .padding(.top, 22)
                .padding(.bottom, 18)

                ConfigurePickerCard(ctx: ctx, flavour: flavour, tint: tint, selected: false, last: true, pick: {}, versions: {})
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    ForEach(flavour.editions) { edition in
                        Button { pick(edition.build) } label: { row(edition) }
                            .buttonStyle(ConfigureCardPress())
                    }
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .toolbar(.hidden, for: .navigationBar)
        .background(ConfigureSheetBackground(tint: tint))
    }

    private func row(_ edition: ConfigureChoices.Edition) -> some View {
        let b = edition.build
        let on = b.id == ctx.build.id
        let runs = AppGroup.runsHere(b)
        let extra = Self.marks(b.rawName)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(b.version)
                        .font(.custom(Mono.regular, size: 18, relativeTo: .title3))
                        .foregroundStyle(on ? ConfigureColour.lift(tint, 0.5) : .white)
                    if let os = b.minOS, !os.isEmpty {
                        Text("Needs iOS \(ConfigurePrint.short(os))+")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(runs ? .white.opacity(0.85) : Theme.caution)
                    }
                }
                Text(([ConfigureChoices.source(b), b.size.flatMap { $0 > 0 ? Fmt.size($0) : nil }, Fmt.age(b.date)] + extra)
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if on {
                Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(ConfigureColour.lift(tint, 0.5))
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5) }
        .contentShape(Rectangle())
        .opacity(runs ? 1 : 0.6)
    }

    /// The uploader changes worth knowing, in plain words.
    static func marks(_ raw: String) -> [String?] {
        let t = raw.lowercased()
        var out: [String?] = []
        if t.contains("bonus") { out.append("Bonus tweaks") }
        if t.contains("not patched") { out.append("Not patched") } else if t.contains("patched") { out.append("Patched") }
        if t.contains("no plugins") { out.append("No plugins") }
        return out
    }
}

/// The sheet's canvas: near black, lit from the top by the icon's colour.
private struct ConfigureSheetBackground: View {
    let tint: Color
    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.045, green: 0.045, blue: 0.05)
            RadialGradient(colors: [tint.opacity(0.3), tint.opacity(0.08), .clear], center: .top, startRadius: 0, endRadius: 420)
                .frame(height: 520)
        }
        .ignoresSafeArea()
    }
}
