import SwiftUI
import UIKit

/// Full-screen install surface driven by the engine's stage stream.
/// The middle of the screen stays empty: that's where Apple's "would like to install" alert appears.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession

    var body: some View {
        let phase = session.isDone ? 2 : (session.failure != nil ? 1 : 0)
        ZStack {
            PaletteReader(url: session.request.iconURL, data: session.request.iconPNG) { palette in
                IconGlow(palette: palette, height: phase == 2 ? 760 : 460)
            }
            switch phase {
            case 2: DoneView(session: session).transition(.opacity)
            case 1: FailureView(session: session).transition(.opacity)
            default: RunningView(session: session).transition(.opacity)
            }
        }
        .animation(Theme.smooth, value: phase)
        .statusBarHidden(false)
    }
}

// MARK: - Running

private struct RunningView: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) {
                topBar
                header.padding(.top, 12)
                figure.padding(.top, 8)
                bar.padding(.top, 8)
                // Apple's alert sits around the vertical centre: leave it alone, point nothing at it.
                Color.clear.frame(height: max(190, geo.size.height * 0.27))
                steps
                if session.isFirstInstall {
                    Text("Apple's prompt names \u{201C}fastsign.dev\u{201D}: that's where FastSign hands the app to iOS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.margin + 4)
        }
    }

    private var topBar: some View {
        GlassGroup { topBarContent }
    }

    private var topBarContent: some View {
        HStack {
            GlassIconButton(systemImage: "chevron.down", label: "Hide") { model.showInstallSheet = false }
            Spacer()
            if canCancel {
                Button("Cancel") { model.cancel() }
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .glassCapsule()
                    .transition(.opacity)
            }
        }
        .padding(.top, 8)
        .animation(Theme.smooth, value: canCancel)
    }

    private var canCancel: Bool {
        switch session.stage {
        case .queued, .downloading, .preparing, .signing, .verifying: true
        default: false
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppIcon(url: session.request.iconURL, data: session.request.iconPNG, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.request.title).font(.headline).lineLimit(1)
                if let sub = session.request.subtitle {
                    Text(sub).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    /// The big figure: Plex Mono Regular (not hairline), stage-weighted, never a countdown.
    private var figure: some View {
        let pct = Int((session.progress * 100).rounded(.down))
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(pct)")
                .font(.custom(Mono.regular, size: 104, relativeTo: .largeTitle))
                .contentTransition(.numericText(value: Double(pct)))
                .monospacedDigit()
            Text("%")
                .font(.custom(Mono.regular, size: 34, relativeTo: .title))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pct) percent")
    }

    private var bar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised)
                Capsule().fill(Theme.lime)
                    .frame(width: max(6, geo.size.width * session.progress))
                    .animation(.linear(duration: 0.3), value: session.progress)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var steps: some View {
        VStack(spacing: 0) {
            ForEach(InstallSession.Step.allCases, id: \.self) { step in
                let state = session.state(of: step)
                LeaderRow(label: session.label(for: step), value: session.value(for: step),
                          emphasised: state == .active, dimmed: state == .waiting) {
                    StepMark(state: state, step: step)
                }
            }
        }
    }
}

private struct StepMark: View {
    let state: InstallSession.StepState
    let step: InstallSession.Step

    var body: some View {
        ZStack {
            switch state {
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .modifier(TickAppear())
            case .active:
                if step == .approve {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.secondary)
                        .symbolEffect(.pulse, options: .repeating)
                } else {
                    ProgressView().controlSize(.small)
                }
            case .waiting:
                EmptyView()
            }
        }
        .animation(Theme.snappy, value: state)
    }
}

/// Ticks draw in on iOS 26, pop on 17-25.
struct TickAppear: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.transition(.symbolEffect(.drawOn))
        } else {
            content.transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }
}

// MARK: - Done ("YouTube is ready")

private struct DoneView: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlassIconButton(systemImage: "xmark", label: "Close") { model.dismissSession() }
                Spacer()
            }
            .padding(.top, 8)

            Spacer()
            VStack(spacing: 8) {
                AppIcon(url: session.request.iconURL, data: session.request.iconPNG, size: 120)
                    .scaleEffect(appeared ? 1 : 0.85)
                    .padding(.bottom, 16)
                Text("\(session.request.options.displayName ?? session.request.title) is ready")
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text("On your Home Screen")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Theme.margin)
            Spacer()

            VStack(spacing: 0) {
                LeaderRow(label: "Signed on this iPhone", value: session.signSeconds.map(Fmt.seconds) ?? "") {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                }
                Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 0.5)
                LeaderRow(label: session.downloaded ? "Downloaded and installed" : "Installed",
                          value: Fmt.size(session.request.sizeBytes ?? session.downloadTotal)) {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
            .background(Theme.card.opacity(0.9), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))

            PrimaryButton(title: "Open") {
                model.open(session.request.options.bundleID ?? session.request.bundleID)
                model.dismissSession()
            }
            .padding(.top, 16)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, Theme.margin)
        .onAppear { withAnimation(Theme.morph) { appeared = true } }
    }
}

// MARK: - Failure

private struct FailureView: View {
    @Environment(AppModel.self) private var model
    let session: InstallSession
    @State private var copied = false

    var body: some View {
        let failure = session.failure ?? InstallFailure(title: "Something went wrong", reason: "", action: nil, log: "")
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                GlassIconButton(systemImage: "xmark", label: "Close") { model.dismissSession() }
                Spacer()
            }
            .padding(.top, 8)

            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                AppIcon(url: session.request.iconURL, data: session.request.iconPNG, size: 64)
                    .saturation(0)
                    .opacity(0.7)
                    .padding(.bottom, 8)
                Text(failure.title)
                    .font(.title.bold())
                Text(failure.reason)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = failure.action, !isRetry(action) {
                    Text(action)
                        .font(.body.weight(.semibold))
                        .padding(.top, 4)
                }
            }
            .padding(.bottom, 28)

            VStack(spacing: 0) {
                ForEach(InstallSession.Step.allCases, id: \.self) { step in
                    let state = session.state(of: step)
                    let failedHere = step == session.failedStep
                    LeaderRow(label: label(step, failedHere: failedHere), value: state == .done ? session.value(for: step) : "",
                              emphasised: failedHere, dimmed: state == .waiting && !failedHere) {
                        if state == .done {
                            Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                        } else if failedHere {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.failure)
                        }
                    }
                }
            }
            Spacer()

            PrimaryButton(title: buttonTitle(failure)) { model.retry() }
            Button {
                UIPasteboard.general.string = session.logText + "\n\n" + failure.log
                copied = true
            } label: {
                Text(copied ? "Copied" : "Copy Log")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentTransition(.opacity)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .sensoryFeedback(.success, trigger: copied)
        }
        .padding(.horizontal, Theme.margin + 4)
    }

    private func isRetry(_ action: String) -> Bool { action.lowercased().contains("try") }

    private func buttonTitle(_ f: InstallFailure) -> String {
        if let a = f.action, isRetry(a) { return a }
        return "Try Again"
    }

    private func label(_ step: InstallSession.Step, failedHere: Bool) -> String {
        switch step {
        case .sign: return failedHere ? "Signing on iPhone" : "Signed on iPhone"
        case .approve: return "Tap Install in Apple's prompt"
        case .install: return "Installing to Home Screen"
        }
    }
}
