import SwiftUI

private enum EarlyAccessText {
    static let title = "FastSign is still in development"
    static let message = "Bugs might happen here and there. If you run into one or have ideas, drop it in the Discord. I'm fixing things and adding features constantly."
}

/// The welcome screen's copy of the note: the words and both rows in one card.
struct EarlyAccessCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(EarlyAccessText.title).font(.headline)
                Text(EarlyAccessText.message).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            RowSeparator(leadingInset: 16)
            EarlyAccessRows()
        }
        .cardBackground()
    }
}

/// The same note as a sheet, once, for copies that were already set up.
struct EarlyAccessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var height: CGFloat = 460

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(EarlyAccessText.title).font(.title2.bold())
                Text(EarlyAccessText.message).foregroundStyle(.secondary).padding(.top, 10)
                EarlyAccessRows().cardBackground(Theme.sheetCard).padding(.top, 24)
                PrimaryButton(title: "Continue") { dismiss() }.padding(.top, 24)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .tint(.primary)
        .preferredColorScheme(model.prefs.appearance.scheme)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
    }
}

private struct EarlyAccessRows: View {
    var body: some View {
        VStack(spacing: 0) {
            if SelfUpdateLive.updatesItself, SelfUpdateLive.configuredSource != nil {
                BetaToggle().padding(.horizontal, 16).padding(.vertical, 12)
                RowSeparator(leadingInset: 16)
            }
            DiscordLink().padding(.horizontal, 16).frame(minHeight: 52)
        }
    }
}

struct BetaToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(get: { model.selfUpdate.wantsBeta }, set: { model.selfUpdate.setBeta($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Beta updates")
                Text("Try new features and fixes early. Beta versions may have more bugs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // The app's tint is .primary (white in dark), which would make an on switch a white pill with a white knob.
        .tint(.green)
    }
}

struct DiscordLink: View {
    var body: some View {
        Link(destination: AppModel.discordURL) {
            HStack {
                Text("Join the FastSign Discord").foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
    }
}
