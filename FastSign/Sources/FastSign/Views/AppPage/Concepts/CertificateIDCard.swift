import SwiftUI

struct CertificateIDCard: View {
    let choice: CertificateIDChoice
    @Binding var selection: CertificateIDChoice?
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var status: CertificateIDPolicy.Status?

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
        .disabled(status?.blocked != false || model.isBusy)
        .padding(ConfigurePrint.inset)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .task(id: choice) { refresh() }
        .onChange(of: phase) { _, new in if new == .active { refresh() } }
        .onChange(of: model.isBusy) { _, busy in if !busy { refresh() } }
    }

    private func refresh() {
        let result = model.certificateStatus(id: choice.id, app: choice.app, team: choice.team)
        status = result
        if result.blocked { selection = nil }
    }

    private var message: String {
        switch status {
        case .own: "FastSign uses this ID. Choose a different profile to use it here."
        case .occupied:
            if let owner = model.certificateRecord(choice.id) {
                "\(owner.name) already uses this ID. Leave this off to install alongside it."
            } else {
                "Another app uses this ID. Leave this off to install alongside it."
            }
        case .uncertain: "May help Live Activities and Dynamic Island. iOS can’t confirm this ID is free. Only one app can use it at a time."
        case .existing: "Turn this on to use the copy already installed with this ID."
        case .available: "May help Live Activities and Dynamic Island. Only one app can use this ID at a time."
        case nil: "Checking whether this ID is available…"
        }
    }
}
