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
}

/// First launch: what FastSign does, then Add Certificate or a look around without one.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var importing = false

    var body: some View {
        NavigationStack {
            if importing {
                CertificateImportView(initialFiles: []) {
                    if model.activeCertificate != nil { model.showOnboarding = false } else { importing = false }
                }
            } else {
                // Small iPhones and large text: the same page, scrolling.
                ViewThatFits(in: .vertical) {
                    page
                    ScrollView { page }.scrollBounceBehavior(.basedOnSize)
                }
                .frame(maxHeight: .infinity)
                // A certificate link or file opened before any certificate: straight to Add Certificate, which takes it.
                .onChange(of: model.incomingCertificateLinks, initial: true) { _, links in
                    if !links.isEmpty { withAnimation(Theme.smooth) { importing = true } }
                }
                .onChange(of: model.incomingCertificateFiles, initial: true) { _, files in
                    if !files.isEmpty { withAnimation(Theme.smooth) { importing = true } }
                }
                .background(Theme.canvas)
            }
        }
        .onAppear { model.markEarlyAccessSeen() }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 8)
            Text("[ ] * [ ]")
                .font(.custom(Mono.medium, size: 28))
                .foregroundStyle(Theme.limeText)
                .accessibilityHidden(true)
                .padding(.bottom, 16)
            Text(Device.isPad ? "Get any app on this iPad" : "Get any app on this iPhone")
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
            Text(Device.isPad ? "Signed with your own developer certificate, right here on the iPad."
                              : "Signed with your own developer certificate, right here on the phone.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            Spacer(minLength: 16)
            EarlyAccessCard()
                .padding(.bottom, 16)
            PrimaryButton(title: "Add Certificate") { withAnimation(Theme.smooth) { importing = true } }
            Button("Look Around First") { model.skipCertificate() }
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 50)
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .modifier(PadReadableWidth())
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
