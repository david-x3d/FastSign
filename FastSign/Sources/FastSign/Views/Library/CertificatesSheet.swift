import SwiftUI

/// Every certificate as a Wallet-style stack: the others as strips behind, the active pass in front.
/// Tap a strip to switch; its status, a check with Apple and removal sit under the stack.
struct CertificatesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var checking = false
    @State private var confirmRemove: Certificate?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    stack
                    Text(caption)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 16)
                    if let active = model.activeCertificate {
                        details(active).padding(.top, Theme.groupGap)
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(Theme.smooth, value: model.activeCertificate)
                .animation(Theme.smooth, value: model.certificates)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { adding = true } label: {
                    Text("Add Certificate")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .controlSize(.large)
                .glassAction()
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 8)
            }
            .navigationTitle("Certificates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { CloseButton { dismiss() } }
            }
            .sheet(isPresented: $adding) {
                NavigationStack { CertificateImportView(initialFiles: []) }
                    .padSheet()
            }
            .confirmationDialog("Remove this certificate?", isPresented: Binding(get: { confirmRemove != nil },
                                                                                set: { if !$0 { confirmRemove = nil } }),
                                titleVisibility: .visible, presenting: confirmRemove) { c in
                Button("Remove", role: .destructive) { withAnimation(Theme.smooth) { model.remove(c) } }
            } message: { _ in
                Text("Apps already installed keep working until it ends. You'll need it again to update them.")
            }
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.sheet)
    }

    private var others: [Certificate] {
        model.certificates.filter { $0.id != model.activeCertificate?.id }
    }

    private var caption: String {
        if model.activeCertificate == nil { return "Add a certificate to sign apps." }
        return others.isEmpty ? "This card signs every app you get." : "The front card signs new installs. Tap another to switch."
    }

    /// Strips overlap by 24, so each shows 64 pt (a full touch target); the pass sits in front.
    private var stack: some View {
        VStack(spacing: -24) {
            ForEach(Array(others.enumerated()), id: \.element.id) { i, c in
                Button { withAnimation(Theme.smooth) { model.setActive(c) } } label: { CertificateStrip(certificate: c) }
                    .buttonStyle(PressScale())
                    .zIndex(Double(i))
                    .accessibilityHint("Use this certificate for new installs")
                    .contextMenu {
                        Button("Use", systemImage: "checkmark.circle") { withAnimation(Theme.smooth) { model.setActive(c) } }
                        Button("Remove", systemImage: "trash", role: .destructive) { confirmRemove = c }
                    }
            }
            if let active = model.activeCertificate {
                CertificatePass(certificate: active)
                    .zIndex(Double(others.count))
                    .shadow(color: .black.opacity(others.isEmpty ? 0 : 0.35), radius: 12, y: -4)
                    .accessibilityAddTraits(.isSelected)
            }
        }
    }

    /// Status in words for the front card: this iPhone, Apple's check, Developer Mode, removal.
    private func details(_ c: Certificate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                row("This iPhone", value: deviceValue(c), warn: c.includesThisDevice == false)
                divider
                Button {
                    checking = true
                    Task { await model.checkRevocation(); checking = false }
                } label: {
                    HStack {
                        Text("Apple's check").foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if checking {
                            ProgressView()
                        } else {
                            Text(statusValue(c))
                                .foregroundStyle(c.revoked == true ? AnyShapeStyle(Pass.red) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(checking)
                .accessibilityHint("Checks with Apple now")
                divider
                Button(role: .destructive) { confirmRemove = c } label: {
                    HStack {
                        Text("Remove This Certificate").foregroundStyle(Pass.red)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Theme.sheetRow, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            if c.kind.needsDeveloperMode {
                Text("Needs Developer Mode on this iPhone (Settings, Privacy and Security).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 16)
    }

    private func row(_ label: String, value: String, warn: Bool) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(warn ? AnyShapeStyle(Pass.amber) : AnyShapeStyle(.secondary)).lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }

    private func deviceValue(_ c: Certificate) -> String {
        switch c.includesThisDevice {
        case true?: "Included"
        case false?: "Not in its profile"
        case nil: "Can't tell"
        }
    }

    private func statusValue(_ c: Certificate) -> String {
        let when = c.checkedAt.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? ""
        switch c.revoked {
        case true?: return "Revoked" + when
        case false?: return "Valid" + when
        case nil: return "Not checked"
        }
    }
}

/// A certificate behind the pass: holder and type, and days left in Mono (or what went wrong, in words).
struct CertificateStrip: View {
    let certificate: Certificate

    var body: some View {
        let status = PassStatus(certificate)
        let dead = status == .revoked || status == .ended
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Pass.holder(certificate))
                    .font(.title2.bold())
                    .foregroundStyle(dead ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Text(certificate.kind.title)
                    .font(.subheadline)
                    .foregroundStyle(dead ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            trailing(status)
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, minHeight: Pass.stripHeight, alignment: .top)
        .background {
            ZStack {
                Color(red: 30 / 255, green: 30 / 255, blue: 32 / 255)
                RadialGradient(colors: [.white.opacity(0.05), .clear], center: .topLeading, startRadius: 0, endRadius: 300)
                RoundedRectangle(cornerRadius: Pass.radius, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Pass.radius, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(status))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func trailing(_ status: PassStatus) -> some View {
        switch status {
        case .revoked:
            Text(certificate.checkedAt.map { "Revoked " + Pass.shortDate($0) } ?? "Revoked")
                .font(.body).foregroundStyle(Pass.red).padding(.top, 4)
        case .ended:
            Text("Ended " + Pass.shortDate(certificate.expires))
                .font(.body).foregroundStyle(Pass.red).padding(.top, 4)
        default:
            let days = Fmt.days(until: certificate.expires)
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text("\(days)")
                    .font(.custom(Mono.regular, size: 28, relativeTo: .title))
                    .foregroundStyle(status == .fine ? AnyShapeStyle(.primary) : AnyShapeStyle(status.accent))
                Text(days == 1 ? "day" : "days").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ status: PassStatus) -> String {
        let head = "\(Pass.holder(certificate)), \(certificate.kind.title)"
        switch status {
        case .revoked: return head + ", revoked"
        case .ended: return head + ", ended"
        default:
            let d = Fmt.days(until: certificate.expires)
            return head + ", \(d) \(d == 1 ? "day" : "days") left"
        }
    }
}
