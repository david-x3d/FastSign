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
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                FactStrip(facts: [
                    .init(label: "Version", value: inspection.version),
                    .init(label: "Needs iOS", value: inspection.minimumOS),
                    .init(label: "Size", value: Fmt.size(inspection.sizeBytes)),
                    .init(label: "Encrypted", value: inspection.encrypted ? "Yes" : "No", mono: false),
                ], fill: Theme.raised)
                .padding(.top, 20)

                if !inspection.injectedLibraries.isEmpty {
                    group(title: "Injected", items: inspection.injectedLibraries, mono: true)
                }
                if !inspection.extensions.isEmpty {
                    group(title: "Extensions", items: inspection.extensions.map(Self.extensionName), mono: false)
                }

                if checked, !checks.isEmpty {
                    Text(checks.worst == .blocker ? "Can't install yet" : "Checks")
                        .font(.headline)
                        .padding(.top, 24)
                    PreflightTable(checks: checks)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) { actions }
        .overlay(alignment: .topTrailing) {
            GlassIconButton(systemImage: "xmark", label: "Close") { dismiss() }
                .padding(16)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Theme.card)
        .task {
            let r = await model.engine.preflight(inspection, sizeBytes: inspection.sizeBytes,
                                                 minimumOS: inspection.minimumOS, bundleID: inspection.bundleID)
            withAnimation(Theme.smooth) { checks = r; checked = true }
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
            Spacer(minLength: 52)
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
                        .padding(.horizontal, 16)
                        .overlay(alignment: .bottom) {
                            if i < items.count - 1 {
                                Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 16)
                            }
                        }
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.top, 24)
    }

    private var actions: some View {
        let blocked = checks.worst == .blocker || inspection.encrypted
        return VStack(spacing: 4) {
            PrimaryButton(title: "Install", enabled: checked && !blocked) {
                model.installImported(local: local, inspection: inspection, secondCopy: false)
            }
            Button {
                model.installImported(local: local, inspection: inspection, secondCopy: true)
            } label: {
                Text("Install as Second Copy")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.plain)
            .disabled(!checked || blocked)
            .opacity(!checked || blocked ? 0.4 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .background(Theme.card)
    }

    /// "ShareExtension.appex" -> "Share Extension"
    static func extensionName(_ appex: String) -> String {
        var s = appex
        if s.hasSuffix(".appex") { s.removeLast(6) }
        var out = ""
        for (i, ch) in s.enumerated() {
            if i > 0, ch.isUppercase, let prev = out.last, prev.isLowercase { out.append(" ") }
            out.append(ch)
        }
        return out
    }
}
