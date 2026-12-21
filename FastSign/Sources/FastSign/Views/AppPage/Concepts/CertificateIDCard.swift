import SwiftUI

struct CertificateIDCard: View {
    let choice: CertificateIDChoice
    @Binding var selection: CertificateIDChoice?
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @ViewState private var status: CertificateIDPolicy.Status?

    var body: some View {
        Toggle(isOn: Binding(get: { selection == choice }, set: { enabled in
            refresh()
            selection = enabled && status?.blocked == false ? choice : nil
        })) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Use certificate ID").font(.headline)
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Rich green tint keeps strong white-thumb-on-track contrast independent of the app's lime accent,
        // while Theme.raised adapts cleanly to light and dark mode alongside the build card above.
        .tint(Self.onTint)
        .disabled(status?.blocked != false || model.isBusy)
        .accessibilityLabel("Use certificate ID")
        .accessibilityValue(selection == choice ? "On" : "Off")
        .accessibilityHint(accessibilityHint)
        .padding(ConfigurePrint.inset)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: choice) { refresh() }
        .onChange(of: phase) { _, new in if new == .active { refresh() } }
        .onChange(of: model.isBusy) { _, busy in if !busy { refresh() } }
    }

    private func refresh() {
        let result = model.certificateStatus(id: choice.id, app: choice.app, team: choice.team)
        status = result
        if result.blocked { selection = nil }
    }

    private static let onTint = Color(red: 40 / 255, green: 167 / 255, blue: 69 / 255)

    private var message: String {
        switch status {
        case .own: "FastSign uses this ID. Choose another profile."
        case .occupied:
            if let owner = model.certificateRecord(choice.id) {
                "\(owner.name) uses this ID. Leave this off to install alongside it."
            } else {
                "Another app uses this ID. Leave this off to install alongside it."
            }
        case .uncertain: "May help Live Activities and Dynamic Island. iOS can’t confirm it’s free; only one app can use it."
        case .existing: "Turn this on to use the copy already installed."
        case .available: "May help Live Activities and Dynamic Island. Only one app can use this ID."
        case nil: "Checking whether this ID is free…"
        }
    }

    private var accessibilityHint: String {
        model.isBusy ? "Unavailable while an install is running. Wait for it to finish." : message
    }
}
