import SwiftUI

/// Where a certificate stands, in the order that matters to someone holding it.
enum PassStatus: Equatable {
    case fine, ending, notThisPhone, ended, revoked

    init(_ c: Certificate, now: Date = .now) {
        if c.revoked == true { self = .revoked }
        else if c.expires <= now { self = .ended }
        else if c.includesThisDevice == false { self = .notThisPhone }
        else if Fmt.days(until: c.expires, from: now) < PassStatus.endingDays { self = .ending }
        else { self = .fine }
    }

    /// Two weeks: long enough to get a new certificate before apps stop opening (preflight warns from 7).
    static let endingDays = 14

    var isProblem: Bool { self != .fine }

    /// iOS orange for "act soon", iOS red for "already broken".
    var accent: Color {
        switch self {
        case .fine: .white
        case .ending, .notThisPhone: Pass.amber
        case .ended, .revoked: Pass.red
        }
    }

    /// The mark inside the seal: cut out of white, black on amber, white on red.
    var glyph: Color {
        switch self {
        case .fine: .black
        case .ending, .notThisPhone: .black
        case .ended, .revoked: .white
        }
    }

    var symbol: String {
        switch self {
        case .fine: "checkmark.seal.fill"
        case .ending, .notThisPhone: "exclamationmark.circle.fill"
        case .ended, .revoked: "xmark.seal.fill"
        }
    }

    /// The one line under the pass when something needs doing.
    var advice: String? {
        switch self {
        case .fine: nil
        case .ending: "Your apps stop opening when it ends."
        case .notThisPhone: "This iPhone isn't in its profile."
        case .ended: "It has ended, so its apps won't open."
        case .revoked: "Apple revoked it, so its apps won't open."
        }
    }
}

enum Pass {
    static let amber = Color(red: 1, green: 159 / 255, blue: 10 / 255)
    static let red = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    /// The card itself: #18181a, a step above the canvas.
    static let surface = Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255)
    static let height: CGFloat = 200
    static let stripHeight: CGFloat = 88
    static let radius: CGFloat = 26

    static func holder(_ c: Certificate) -> String { c.teamName.isEmpty ? c.name : c.teamName }

    /// "15 Jul 2027", or "Mon 21 Dec" when it's close enough that the weekday helps.
    static func date(_ d: Date, now: Date = .now) -> String {
        let soon = abs(d.timeIntervalSince(now)) < 60 * 86_400
        return soon ? d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    : d.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func shortDate(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated)) }
}

/// The active certificate as a card you hold: holder, type, a guilloche, days left in Mono and the end date.
/// Always dark (it's an object, like a Wallet pass), so light appearance keeps the same card.
struct CertificatePass: View {
    let certificate: Certificate
    /// A second clause on the type line ("Notifications work"), for the import sheet's choice.
    var detail: String? = nil
    /// The import sheet's print (Add Certificate): days counting up and the seal not yet stamped. nil in Library.
    var printing: PassPrinting? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var figure: CGFloat = 56

    var body: some View {
        let status = PassStatus(certificate)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Pass.holder(certificate))
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(detail.map { certificate.kind.title + " \u{00B7} " + $0 } ?? certificate.kind.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                seal(status)
            }
            Spacer(minLength: 24)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    figureView(status)
                    Spacer(minLength: 8)
                    endLine(status)
                }
                VStack(alignment: .leading, spacing: 4) {
                    figureView(status)
                    endLine(status)
                }
            }
        }
        .padding([.horizontal, .top], Theme.margin)
        // The figure's descender space already sits under its baseline: 8 more puts the baseline about 24 up.
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: Pass.height, alignment: .topLeading)
        .background { PassSurface(tint: status.isProblem ? status.accent : nil) }
        .clipShape(RoundedRectangle(cornerRadius: Pass.radius, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(status))
    }

    /// The seal. While printing it is the blank pass's outline until it stamps on: filled, 1.5 to 1 with overshoot.
    @ViewBuilder private func seal(_ status: PassStatus) -> some View {
        let stamped = printing?.stamped ?? true
        Image(systemName: stamped ? status.symbol : "checkmark.seal")
            .font(.system(size: 24))
            .symbolRenderingMode(stamped ? .palette : .monochrome)
            .foregroundStyle(stamped ? AnyShapeStyle(status.glyph) : AnyShapeStyle(.tertiary),
                             stamped ? AnyShapeStyle(status.accent) : AnyShapeStyle(.tertiary))
            .frame(width: 28, height: 28)
            .keyframeAnimator(initialValue: 1.0, trigger: stamped) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                // Runs only when `stamped` flips, which happens only mid-print.
                CubicKeyframe(1.5, duration: 0.001)
                SpringKeyframe(1.0, duration: 0.25, spring: .bouncy(duration: 0.25, extraBounce: 0.25))
            }
    }

    @ViewBuilder private func figureView(_ status: PassStatus) -> some View {
        switch status {
        case .revoked, .ended:
            Text(status == .revoked ? "Revoked" : "Ended")
                .font(.largeTitle.bold())
                .foregroundStyle(status.accent)
        default:
            let days = printing?.days ?? Fmt.days(until: certificate.expires)
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text("\(days)")
                    .font(.custom(Mono.regular, size: figure))
                    .foregroundStyle(status == .fine ? AnyShapeStyle(.white) : AnyShapeStyle(status.accent))
                    .contentTransition(.numericText(value: Double(days)))
                    .fixedSize()
                Text(days == 1 ? "day left" : "days left")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }

    private func endLine(_ status: PassStatus) -> some View {
        let text: String = switch status {
        case .revoked: certificate.checkedAt.map { "Checked " + Pass.shortDate($0) } ?? ""
        case .ended: Pass.date(certificate.expires)
        default: "Ends " + Pass.date(certificate.expires)
        }
        return Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func accessibilityText(_ status: PassStatus) -> String {
        let days = Fmt.days(until: certificate.expires)
        let head = "Certificate, \(Pass.holder(certificate)), \(certificate.kind.title)"
        switch status {
        case .revoked: return head + ", revoked by Apple"
        case .ended: return head + ", ended " + certificate.expires.formatted(date: .long, time: .omitted)
        default:
            let ends = certificate.expires.formatted(date: .long, time: .omitted)
            return head + ", \(days) \(days == 1 ? "day" : "days") left, ends \(ends)"
                + (status == .notThisPhone ? ", this iPhone isn't in its profile" : "")
        }
    }
}

/// The pass mid-print on the Add Certificate sheet.
struct PassPrinting: Equatable {
    var days: Int?
    var stamped: Bool
}

/// #18181a, a 7 % white light from the top-left, an optional status tint, the guilloche and a hairline rim.
struct PassSurface: View {
    var tint: Color?
    var body: some View {
        ZStack {
            Pass.surface
            RadialGradient(colors: [.white.opacity(0.07), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
            if let tint {
                RadialGradient(colors: [tint.opacity(0.16), .clear], center: .topLeading, startRadius: 0, endRadius: 340)
            }
            Guilloche()
            RoundedRectangle(cornerRadius: Pass.radius, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
        }
    }
}

/// Security-print rosette from the top-right corner: 18 rings, each a pair of gently waved lines half a wave
/// apart, so they weave like a banknote instead of reading as plain contour lines. 5 % white, drawn once.
struct Guilloche: View {
    var body: some View {
        Canvas(rendersAsynchronously: true) { ctx, size in
            let origin = CGPoint(x: size.width + 8, y: -12)
            let rings = 18
            let inner = size.width * 0.34, step = size.width * 0.052
            var path = Path()
            for i in 0..<rings {
                let r0 = inner + CGFloat(i) * step
                let amp = 1.2 + CGFloat(i) * 0.12
                for phase in [0.0, Double.pi] {
                    var first = true
                    let steps = 220
                    for s in 0...steps {
                        let t = Double.pi / 2 + Double.pi / 2 * Double(s) / Double(steps)
                        let r = r0 + amp * CGFloat(sin(t * 44 + phase + Double(i) * 0.5))
                        let p = CGPoint(x: origin.x + r * CGFloat(cos(t)), y: origin.y + r * CGFloat(sin(t)))
                        if first { path.move(to: p); first = false } else { path.addLine(to: p) }
                    }
                }
            }
            ctx.stroke(path, with: .color(.white.opacity(0.05)), lineWidth: 0.75)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The pass in Library. With more certificates, their top edges show above it like cards in Wallet
/// (one edge for two, two for three or more). Tapping opens the certificates sheet.
struct PassStack: View {
    let certificate: Certificate
    let count: Int
    /// A new certificate flying in from the Add Certificate sheet: the front pass only, the edges stay put.
    var passOffset: CGFloat = 0
    let action: () -> Void

    var body: some View {
        let edges = min(max(count - 1, 0), 2)
        Button(action: action) {
            ZStack(alignment: .top) {
                if edges == 2 {
                    edge(Color(red: 46 / 255, green: 46 / 255, blue: 50 / 255)).padding(.horizontal, 24)
                }
                if edges >= 1 {
                    edge(Color(red: 35 / 255, green: 35 / 255, blue: 38 / 255))
                        .padding(.horizontal, 12)
                        .padding(.top, CGFloat(edges - 1) * 8)
                }
                CertificatePass(certificate: certificate)
                    .padding(.top, CGFloat(edges) * 8)
                    .offset(y: passOffset)
            }
        }
        .buttonStyle(PressScale())
        .accessibilityHint(count > 1 ? "Switch or add certificates" : "Certificate details")
    }

    private func edge(_ c: Color) -> some View {
        RoundedRectangle(cornerRadius: Pass.radius, style: .continuous)
            .fill(c)
            .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            .frame(height: 40)
            .accessibilityHidden(true)
    }
}

/// No certificate yet: the same footprint as a pass, so the page doesn't jump once one is added.
struct EmptyPass: View {
    let add: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("No certificate")
                .font(.title2.bold())
            Text("Add one to sign apps on this iPhone.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 24)
            HStack {
                Spacer()
                Button(action: add) {
                    Text("Add Certificate")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(LimeCapsuleStyle())
            }
        }
        .padding(Theme.margin)
        .frame(maxWidth: .infinity, minHeight: Pass.height, alignment: .topLeading)
        .background { PassSurface() }
        .clipShape(RoundedRectangle(cornerRadius: Pass.radius, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}
