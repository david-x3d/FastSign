import SwiftUI

/// The app page's card around the switch.
struct CertificateIDCard: View {
    let choice: CertificateIDChoice
    @Binding var selection: CertificateIDChoice?

    var body: some View {
        CertificateIDToggle(choice: choice, selection: $selection)
            // Rich green tint keeps strong white-thumb-on-track contrast independent of the app's lime accent,
            // while Theme.raised adapts cleanly to light and dark mode alongside the build card above.
            .tint(Self.onTint)
            .padding(ConfigurePrint.inset)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: ConfigurePrint.radius, style: .continuous))
    }

    private static let onTint = Color(red: 40 / 255, green: 167 / 255, blue: 69 / 255)
}

/// "Use certificate ID" and its live status, on the app page and in Customise. Where it sits (padding, surface, tint)
/// is up to the page.
struct CertificateIDToggle: View {
    let choice: CertificateIDChoice
    @Binding var selection: CertificateIDChoice?
    var titleFont: Font = .headline
    var spacing: CGFloat = 5
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @ViewState private var status: CertificateIDPolicy.Status?

    var body: some View {
        Toggle(isOn: Binding(get: { selection == choice }, set: { enabled in
            refresh()
            selection = enabled && status?.blocked == false ? choice : nil
        })) {
            VStack(alignment: .leading, spacing: spacing) {
                Text("Use certificate ID").font(titleFont)
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(status?.blocked != false || model.isBusy)
        .accessibilityLabel("Use certificate ID")
        .accessibilityValue(selection == choice ? "On" : "Off")
        .accessibilityHint(accessibilityHint)
        .task(id: choice) { refresh() }
        .onChange(of: phase) { _, new in if new == .active { refresh() } }
        .onChange(of: model.isBusy) { _, busy in if !busy { refresh() } }
        .onChange(of: model.certificateRecord(choice.id)?.installedAt) { refresh() }
    }

    private func refresh() {
        let result = model.certificateStatus(id: choice.id, app: choice.app, team: choice.team)
        status = result
        // The app being installed can be on the iPhone before Library has it, and then looks like someone else's.
        if result.blocked, !model.isBusy { selection = nil }
    }

    private var message: String {
        switch status {
        case .own: "FastSign uses this ID. Choose another profile."
        case .occupied:
            if let owner = model.certificateRecord(choice.id) {
                "\(owner.name) uses this ID. Leave this off to install alongside it."
            } else {
                "Another app uses this ID. Leave this off to install alongside it."
            }
        case .left:
            if let owner = model.certificateRecord(choice.id) {
                "\(owner.name) used this ID. Only turn this on if you’ve deleted it."
            } else {
                "Another app used this ID. Only turn this on if you’ve deleted it."
            }
        case .uncertain: "May help Live Activities and Dynamic Island. iOS can’t confirm it’s free; only one app can use it."
        case .existing: selection == choice ? "Uses the copy already installed." : "Turn this on to use the copy already installed."
        case .available: "May help Live Activities and Dynamic Island. Only one app can use this ID."
        case nil: "Checking whether this ID is free…"
        }
    }

    private var accessibilityHint: String {
        model.isBusy ? "Unavailable while an install is running. Wait for it to finish." : message
    }
}
