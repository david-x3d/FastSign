import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Customise, direction B "Home Screen hero". The app page turns
/// into the editor: the icon becomes a true-size Home Screen tile with its label, Change Icon under it, the name as a
/// field, Get where it always is, then Bundle ID and Version, Install alongside, and a quiet More options.
/// One tile means it installs over the app; two tiles (the original and the copy) mean Get a Copy.
struct CustomiseEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var draft: CustomiseDraft
    let build: CatalogueBuild
    let iconURL: URL?
    let extensions: [String]
    @Binding var moreOpen: Bool
    let hero: Namespace.ID
    /// Get / Get a Copy: the page commits the draft and starts the install.
    let get: () -> Void

    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photo: PhotosPickerItem?
    @State private var savingIcon = false
    @State private var iconError = false
    @State private var block: NotificationBlock?
    @FocusState private var focus: Field?

    enum Field: Hashable { case name, bundleID, version }

    private var idProblem: CustomiseDraft.BundleIDProblem? { model.bundleIDProblem(draft) }
    private var versionInvalid: Bool { !CustomiseRules.isValidVersion(draft.version.trimmed) }
    var isValid: Bool { idProblem == nil && !versionInvalid && !draft.name.trimmed.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            tiles
            changeIcon
                .padding(.top, 8)
            nameField
                .padding(.top, 8)
            getButton
                .padding(.horizontal, 8)
                .padding(.top, 24)
            identity
                .padding(.top, 24)
            alongside
                .padding(.top, Theme.groupGap)
            more
                .padding(.top, Theme.groupGap)
                .id("more")
        }
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await useIcon { try await item.loadTransferable(type: Data.self) } }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            Task {
                await useIcon {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }
            }
        }
        .alert("That image can't be used", isPresented: $iconError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Choose a photo or an image file, such as a PNG or JPEG.")
        }
        .alert(block?.title ?? "", isPresented: Binding(get: { block != nil }, set: { if !$0 { block = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(block?.message ?? "")
        }
    }

    // MARK: Hero

    private var previewData: Data? { AppModel.iconPreview(draft.iconID) }

    private var tiles: some View {
        HStack(alignment: .top, spacing: 108 - 64) {
            if draft.isCopy {
                HomeTile(url: iconURL, data: nil, name: draft.originalName)
                    .transition(.offset(x: 54).combined(with: .opacity))
                    .accessibilityLabel("Original, \(draft.originalName)")
            }
            HomeTile(url: draft.iconID == nil ? iconURL : nil, data: previewData, name: draft.name.trimmed.isEmpty ? draft.originalName : draft.name)
                .id(draft.iconID ?? "original")
                .matchedGeometryEffect(id: "icon", in: hero)
                .accessibilityLabel(draft.isCopy ? "Copy, \(draft.name)" : "On the Home Screen, \(draft.name)")
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 96, alignment: .top)
        .animation(Theme.smooth, value: draft.isCopy)
        .accessibilityElement(children: .combine)
    }

    private var changeIcon: some View {
        Menu {
            Button("Choose Photo", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("Choose File", systemImage: "folder") { showFiles = true }
            if draft.iconID != nil {
                Button("Use Original", systemImage: "arrow.uturn.backward") {
                    withAnimation(Theme.smooth) { draft.iconID = nil }
                }
            }
        } label: {
            HStack(spacing: 8) {
                if savingIcon { ProgressView().controlSize(.small) }
                Text("Change Icon")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .glassCapsule()
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityHint("Choose a photo, a file or the original icon")
    }

    private func useIcon(_ load: @escaping () async throws -> Data?) async {
        savingIcon = true
        defer { savingIcon = false }
        do {
            guard let data = try await load() else { throw CustomIconWriter.Failure.unreadable }
            let id = try await CustomIconWriter.save(data)
            withAnimation(Theme.smooth) { draft.iconID = id }
        } catch {
            iconError = true
        }
    }

    private var nameField: some View {
        TextField("Name", text: $draft.name)
            .font(.title2.bold())
            .multilineTextAlignment(.center)
            .submitLabel(.done)
            .focused($focus, equals: .name)
            .padding(.horizontal, 48)
            .frame(minHeight: 52)
            .background(Color(white: 20 / 255).opacity(0.82), in: Capsule())
            .overlay(alignment: .trailing) {
                if focus == .name, !draft.name.isEmpty {
                    Button { draft.name = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                    .accessibilityLabel("Clear name")
                }
            }
            .accessibilityLabel("Name on the Home Screen")
    }

    // MARK: Get

    private var getTitle: String {
        if draft.isCopy { return "Get a Copy" }
        switch model.getState(bundleID: build.bundleID, version: build.version) {
        case .update: return "Update"
        case .open: return "Reinstall"
        default: return "Get"
        }
    }

    private var getButton: some View {
        PrimaryButton(title: getTitle, enabled: isValid && !model.isBusy, action: get)
    }

    // MARK: Bundle ID and Version

    private var identity: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                row(label: "Bundle ID", text: $draft.bundleID, field: .bundleID, edited: draft.isCopy,
                    invalid: idProblem != nil, keyboard: .asciiCapable)
                Divider().overlay(Theme.hairline.opacity(0.5)).padding(.leading, 16)
                row(label: "Version", text: $draft.version, field: .version,
                    edited: draft.version.trimmed != draft.originalVersion, invalid: versionInvalid, keyboard: .numbersAndPunctuation)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            if let problem = idProblem {
                errorLine(problemText(problem))
            }
            if versionInvalid {
                errorLine("Numbers and dots only, like \(draft.originalVersion.isEmpty ? "1.0" : draft.originalVersion).")
            }
        }
        .animation(Theme.smooth, value: idProblem)
        .animation(Theme.smooth, value: versionInvalid)
    }

    private func problemText(_ p: CustomiseDraft.BundleIDProblem) -> String {
        switch p {
        case .characters: "Letters, numbers, hyphens and dots only."
        case .fastSign: "That's FastSign's own bundle ID."
        case .taken: "Another app in your Library uses this bundle ID."
        }
    }

    private func errorLine(_ s: String) -> some View {
        Text(s)
            .font(.footnote)
            .foregroundStyle(Theme.failure)
            .padding(.horizontal, 16)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)
    }

    private func row(label: String, text: Binding<String>, field: Field, edited: Bool, invalid: Bool,
                     keyboard: UIKeyboardType) -> some View {
        let input = TextField(label, text: text)
            .font(Mono.font(.body))
            .foregroundStyle(invalid ? AnyShapeStyle(Theme.failure) : edited ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focus, equals: field)
            .lineLimit(1)
            .accessibilityLabel(label)
            .accessibilityValue(invalid ? "\(text.wrappedValue), not valid" : text.wrappedValue)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.body)
                    HStack {
                        input.multilineTextAlignment(.leading)
                        if invalid { alertGlyph }
                    }
                }
                .padding(.vertical, 12)
            } else {
                HStack(spacing: 12) {
                    Text(label).font(.body).layoutPriority(1)
                    input.multilineTextAlignment(.trailing)
                    if invalid { alertGlyph }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .onTapGesture { focus = field }
    }

    private var alertGlyph: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .font(.system(size: 17))
            .foregroundStyle(Theme.failure)
            .accessibilityHidden(true)
    }

    // MARK: Install alongside

    private var alongside: some View {
        VStack(spacing: 0) {
            toggleRow("Install alongside the original", detail: draft.isCopy ? "A separate app with its own data." : nil,
                      isOn: Binding(get: { draft.isCopy }, set: setCopy))
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func setCopy(_ on: Bool) {
        withAnimation(Theme.smooth) {
            if on {
                let copy = model.newCopy(of: draft.originalID, name: draft.originalName)
                draft.bundleID = copy.bundleID
                if draft.name.trimmed == draft.originalName || draft.name.trimmed.isEmpty {
                    draft.name = copy.name
                    draft.suggestedCopyName = copy.name
                }
            } else {
                draft.bundleID = draft.originalID
                if let s = draft.suggestedCopyName, draft.name.trimmed == s { draft.name = draft.originalName }
                draft.suggestedCopyName = nil
            }
        }
    }

    // MARK: More options

    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(Theme.smooth) { moreOpen.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text("More options").font(.body)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .rotationEffect(.degrees(moreOpen ? 180 : 0))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More options")
            .accessibilityValue(moreOpen ? "Shown" : "Hidden")

            if moreOpen {
                VStack(alignment: .leading, spacing: Theme.groupGap) {
                    switches
                    if draft.isCopy { links }
                    extensionsSection
                }
                .transition(.opacity.combined(with: .offset(y: 16)))
            }
        }
    }

    private var switches: some View {
        VStack(spacing: 0) {
            toggleRow("Show in Files", detail: "Its documents appear in the Files app.", isOn: $draft.options.fileSharing)
            divider
            toggleRow("ProMotion", detail: "Up to 120 Hz on iPhones that have it.", isOn: $draft.options.proMotion)
            divider
            toggleRow("Game Mode", detail: "Asks iOS for Game Mode while it plays.", isOn: $draft.options.gameMode)
            divider
            notificationsRow
            divider
            toggleRow("Liquid Glass off", detail: "Experimental. Apps built for iOS 27 may ignore it.",
                      isOn: $draft.options.liquidGlassOff)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    @ViewBuilder private var notificationsRow: some View {
        if let reason = model.notificationBlock(draft) {
            // Disabled controls get no taps: the whole row explains why instead.
            Button { block = reason } label: {
                toggleRow("Notifications", detail: reason == .changedBundleID ? "Off for a changed bundle ID." : nil,
                          isOn: .constant(false))
                    .disabled(true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Notifications")
            .accessibilityValue("Off, unavailable")
            .accessibilityHint(reason.title)
        } else {
            toggleRow("Notifications", detail: nil, isOn: $draft.options.notifications)
        }
    }

    private var links: some View {
        VStack(spacing: 0) {
            toggleRow("Keep the app's links", detail: "Off sends links to the original instead. Sign-in that returns to the app may stop working.",
                      isOn: $draft.options.keepURLSchemes)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    @ViewBuilder private var extensionsSection: some View {
        if !extensions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Extensions")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
                if model.certificateKeepsExtensions {
                    let names = ExtensionNames.plain(extensions)
                    VStack(spacing: 0) {
                        ForEach(Array(extensions.enumerated()), id: \.element) { i, ext in
                            if i > 0 { divider }
                            toggleRow(names[i].title, detail: names[i].detail, isOn: keep(ext))
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    Text("Turn one off to remove it. The app works without it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                } else {
                    Text("This certificate covers one app, so its \(extensions.count == 1 ? "extension is" : "extensions are") always removed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func keep(_ ext: String) -> Binding<Bool> {
        Binding(get: { !draft.options.removeExtensions.contains(ext) }, set: { on in
            if on { draft.options.removeExtensions.removeAll { $0 == ext } }
            else if !draft.options.removeExtensions.contains(ext) { draft.options.removeExtensions.append(ext) }
        })
    }

    private var divider: some View {
        Divider().overlay(Theme.hairline.opacity(0.5)).padding(.leading, 16)
    }

    private func toggleRow(_ title: String, detail: String?, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // The app's tint is .primary (white in dark), which made an ON switch a white pill with a white knob.
        .tint(.green)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }
}

/// A Home Screen tile at true size: 64 pt icon, 12/14 medium label under it, 6 apart.
struct HomeTile: View {
    let url: URL?
    let data: Data?
    let name: String

    var body: some View {
        VStack(spacing: 6) {
            AppIcon(url: url, data: data, size: 64)
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 84)
                .dynamicTypeSize(...DynamicTypeSize.large)   // a tile label is the Home Screen's size, not the page's
        }
    }
}

/// Plain names for an app's extensions ("YouTubeWidget" -> "Widget"), with the folder name when two read alike.
enum ExtensionNames {
    struct Name { var title: String; var detail: String? }

    static func plain(_ names: [String]) -> [Name] {
        let labels = names.map { n -> String in
            let file = n.hasSuffix(".appex") ? n : n + ".appex"
            let l = EncryptedPolicy.label(of: "PlugIns/" + file)
            let text = [l.what, l.noun].compactMap { $0 }.joined(separator: " ")
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        return names.indices.map { i in
            let dup = labels.filter { $0 == labels[i] }.count > 1
            let stem = names[i].hasSuffix(".appex") ? String(names[i].dropLast(6)) : names[i]
            return Name(title: labels[i], detail: dup ? stem : nil)
        }
    }
}
