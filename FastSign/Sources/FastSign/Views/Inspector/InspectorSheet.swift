import SwiftUI

/// An IPA arrived from outside: show what's in it before anything happens.
struct InspectorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let local: URL
    let inspection: AppInspection

    @State private var checks: [PreflightCheck] = []
    @State private var checked = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    FactStrip(facts: facts, fill: Theme.raised)
                        .padding(.top, 20)

                    preflight.padding(.top, 16)

                    if !inspection.injectedLibraries.isEmpty {
                        group(title: "Injected", items: inspection.injectedLibraries, mono: true)
                    }
                    if !inspection.extensions.isEmpty {
                        group(title: "Extensions", items: inspection.extensions.map(Self.extensionName), mono: false)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(BottomBar { actions })
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { CloseButton { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .task {
            let engineChecks = await model.engine.preflight(inspection, sizeBytes: inspection.sizeBytes,
                                                            minimumOS: inspection.minimumOS, bundleID: inspection.bundleID)
            let found = model.withLibraryChecks(engineChecks, bundleID: inspection.bundleID)
            withAnimation(Theme.smooth) { checks = found; checked = true }
        }
    }

    private var facts: [FactStrip.Fact] {
        var facts: [FactStrip.Fact] = [.init(label: "Version", value: inspection.version)]
        if !inspection.minimumOS.isEmpty { facts.append(.init(label: "Needs iOS", value: inspection.minimumOS)) }
        if inspection.sizeBytes > 0 { facts.append(.init(label: "Size", value: Fmt.size(inspection.sizeBytes))) }
        return facts
    }

    private var attentionChecks: [PreflightCheck] {
        var attention = checks.filter { $0.level == .warning || $0.level == .blocker }
        if inspection.blockedByEncryption, !attention.contains(where: { $0.id == "app.encrypted" }) {
            attention.insert(PreflightCheck(id: "app.encrypted", label: "Encrypted", value: "App Store copy",
                                            level: .blocker, detail: "Only decrypted IPAs can be signed."), at: 0)
        }
        return attention
    }

    /// Rows only for what needs attention; nothing when all is well.
    @ViewBuilder private var preflight: some View {
        let attention = attentionChecks
        if !attention.isEmpty {
            PreflightTable(checks: attention)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            AppIcon(url: nil, data: inspection.iconPNG, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(inspection.name).font(.title2.bold()).lineLimit(1)
                Text(inspection.bundleID)
                    .font(Mono.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
    }

    private func group(title: String, items: [String], mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    Text(item)
                        .font(mono ? Mono.font(.body) : .body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, Theme.margin)
                        .overlay(alignment: .bottom) {
                            if i < items.count - 1 {
                                RowSeparator(leadingInset: Theme.margin)
                            }
                        }
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.top, 24)
    }

    private var actions: some View {
        let blocked = checks.worst == .blocker || inspection.blockedByEncryption
        return VStack(spacing: 8) {
            PrimaryButton(title: "Install", enabled: checked && !blocked) {
                model.installImported(local: local, inspection: inspection, secondCopy: false)
            }
            Button {
                model.installImported(local: local, inspection: inspection, secondCopy: true)
            } label: {
                Text("Install a Copy")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .glassAction()
            .controlSize(.large)
            .disabled(!checked || blocked)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    /// "ShareExtension.appex" -> "Share Extension"
    static func extensionName(_ appex: String) -> String {
        var name = appex
        if name.hasSuffix(".appex") { name.removeLast(6) }
        var spaced = ""
        for char in name {
            if char.isUppercase, let prev = spaced.last, prev.isLowercase { spaced.append(" ") }
            spaced.append(char)
        }
        return spaced
    }
}

/// A bottom action bar the content scrolls under: iOS 26's safe area bar (gets the scroll edge effect),
/// a plain inset with a bar background before.
struct BottomBar<Bar: View>: ViewModifier {
    @ViewBuilder var bar: () -> Bar
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.safeAreaBar(edge: .bottom) { bar() }
        } else {
            content.safeAreaInset(edge: .bottom) { bar().background(.bar) }
        }
    }
}
