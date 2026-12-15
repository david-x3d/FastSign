import SwiftUI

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
                    LeaderRow(label: "This \(Device.name)", value: deviceValue) {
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
        if certificate.includesThisDevice == false { return "This \(Device.name) isn't in the profile" }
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
                    Text(Device.isPad ? "Get any app on this iPad" : "Get any app on this iPhone")
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Device.isPad ? "Signed with your own developer certificate, right here on the iPad."
                                      : "Signed with your own developer certificate, right here on the phone.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                    Spacer()
                    PrimaryButton(title: "Add Certificate") { withAnimation(Theme.smooth) { importing = true } }
                    Button("Look Around First") { model.skipCertificate() }
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .modifier(PadReadableWidth())
                // A certificate link opened before any certificate: straight to Add Certificate, which runs it.
                .onChange(of: model.incomingCertificateLinks, initial: true) { _, links in
                    if !links.isEmpty { withAnimation(Theme.smooth) { importing = true } }
                }
                .background(Theme.canvas)
            }
        }
    }
}

/// iPad: the welcome keeps a phone-like 560 pt column, centred, instead of a title and a lime button stretched
/// across the whole screen. iPhone: nothing.
private struct PadReadableWidth: ViewModifier {
    func body(content: Content) -> some View {
        if Device.isPad {
            content.frame(maxWidth: 560).frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}
