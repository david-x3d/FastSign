import SwiftUI
import UIKit

/// The full-screen install surface: the bar, the Steps sheet, and the screen this install was given when it started.
struct InstallScreen: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession
    @ViewState private var showSteps = false

    var body: some View {
        let phase = session.phase
        NavigationStack {
            Group {
                if session.usesSigningScreen {
                    SigningScreen(session: session, showSteps: $showSteps)
                } else {
                    RingScreen(session: session, showSteps: $showSteps)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if phase.isLive {
                        CloseButton(systemImage: "chevron.down", label: "Hide") { model.showInstallSheet = false }
                    } else {
                        CloseButton { model.dismissSession() }
                    }
                }
                if phase.isLive, session.canCancel {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") { model.cancel() }
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showSteps) { InstallStepsSheet(session: session).padSheet() }
        }
        .statusBarHidden(false)
        #if DEBUG
        .onAppear {
            let defaults = UserDefaults.standard
            if defaults.string(forKey: "FSLens") == "install-steps" || defaults.bool(forKey: "FSSteps") { showSteps = true }
        }
        #endif
    }
}

// MARK: - When it takes a while

/// What the screen offers once an install has sat still.
struct InstallNudge {
    /// iOS can't tell us if its prompt was dismissed, so offer it again after a beat.
    var promptAgain = false
    /// Nothing has moved for a while: Copy Log without waiting for a failure.
    var stuck = false
    var copied = false
}

private struct InstallNudging: ViewModifier {
    let session: InstallSession
    @Binding var nudge: InstallNudge

    func body(content: Content) -> some View {
        content
            .task(id: session.phase == .waiting) {
                nudge.promptAgain = false
                guard session.phase == .waiting else { return }
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                withAnimation(Theme.smooth) { nudge.promptAgain = true }
            }
            .task(id: session.stage) {
                if nudge.stuck { withAnimation(Theme.smooth) { nudge.stuck = false } }
                nudge.copied = false
                guard session.isRunning else { return }
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                withAnimation(Theme.smooth) { nudge.stuck = true }
            }
    }
}

extension View {
    func nudging(_ session: InstallSession, _ nudge: Binding<InstallNudge>) -> some View {
        modifier(InstallNudging(session: session, nudge: nudge))
    }
}

/// The buttons under an install, for each of its phases. They stack in whatever holds them.
struct InstallButtons: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: InstallSession
    @Binding var nudge: InstallNudge
    var openFill: Color = Theme.lime

    var body: some View {
        Group {
            switch session.phase {
            case .done:
                InstallButton(title: "Open", prominent: true, fill: openFill) {
                    model.open(session.request.options.bundleID ?? session.request.bundleID)
                    model.dismissSession()
                }
                InstallButton(title: "Done", prominent: false) { model.dismissSession() }
            case .failed:
                InstallButton(title: "Try Again", prominent: true) { model.retry() }
                copyLog
            case .waiting:
                if nudge.promptAgain {
                    InstallButton(title: "Show Apple's Prompt Again", prominent: false) { model.engine.reopenPrompt() }
                }
                if nudge.stuck { copyLog }
            case .running:
                if nudge.stuck { copyLog }
            }
        }
        .transition(.installButton(reduceMotion: reduceMotion))
    }

    private var copyLog: some View {
        InstallButton(title: nudge.copied ? "Copied" : "Copy Log", prominent: false) {
            UIPasteboard.general.string = session.fullLog
            nudge.copied = true
        }
        .sensoryFeedback(.success, trigger: nudge.copied)
    }
}

extension AnyTransition {
    /// How anything arrives in the stack of buttons.
    static func installButton(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .offset(y: 16).combined(with: .opacity)
    }
}
