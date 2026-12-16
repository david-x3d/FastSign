import SwiftUI

/// Where a certificate stands, in the order that matters to someone holding it.
enum PassStatus: Equatable {
    case fine, ending, notThisPhone, ended, revoked

    init(_ certificate: Certificate, now: Date = .now) {
        if certificate.revoked == true { self = .revoked }
        else if certificate.expires <= now { self = .ended }
        else if certificate.includesThisDevice == false { self = .notThisPhone }
        else if Fmt.days(until: certificate.expires, from: now) < PassStatus.endingDays { self = .ending }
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
        case .fine, .ending, .notThisPhone: .black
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
        case .notThisPhone: "This \(Device.name) isn't in its profile."
        case .ended: "It has ended, so its apps won't open."
        case .revoked: "Apple revoked it, so its apps won't open."
        }
    }
}

/// The certificate pass's shared colours, footprint and wording.
enum Pass {
    static let amber = Color(red: 1, green: 159 / 255, blue: 10 / 255)
    static let red = Theme.failure
    /// The card itself: #18181a, a step above the canvas.
    static let surface = Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255)
    static let height: CGFloat = 200
    static let stripHeight: CGFloat = 88
    static let radius = Theme.cardRadius
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    /// The guilloche's centre, just off the top-right corner. The print's ink spreads from the same point.
    static func rosetteCentre(in size: CGSize) -> CGPoint { CGPoint(x: size.width + 8, y: -12) }

    static func holder(_ certificate: Certificate) -> String {
        certificate.teamName.isEmpty ? certificate.name : certificate.teamName
    }

    /// "15 Jul 2027", or "Mon 21 Dec" when it's close enough that the weekday helps.
    static func date(_ date: Date, now: Date = .now) -> String {
        let soon = abs(date.timeIntervalSince(now)) < 60 * 86_400
        return soon ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func shortDate(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated)) }
}

extension View {
    /// A pass's footprint: full width, at least `Pass.height`, clipped to its corners, and always dark (it's an
    /// object, like a Wallet pass).
    func passCard<Background: View>(@ViewBuilder background: () -> Background) -> some View {
        frame(maxWidth: .infinity, minHeight: Pass.height, alignment: .topLeading)
            .background(content: background)
            .clipShape(Pass.shape)
            .environment(\.colorScheme, .dark)
    }
}

/// The active certificate as a card you hold: holder, type, a guilloche, days left in Mono and the end date.
struct CertificatePass: View {
    let certificate: Certificate
    /// A second clause on the type line ("Notifications work"), for the import sheet's choice.
    var detail: String? = nil
    /// The import sheet's print (Add Certificate): days counting up and the seal not yet stamped. nil in Library.
    var printing: PassPrinting? = nil
    /// Library's fan: only the front card wears the seal; the cards behind show days left there instead.
    var showsSeal = true
    /// Library's open fan: the type line counts the card's apps ("Ad hoc, 5 apps"). Replaces the type line.
    var kindLine: String? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var figure: CGFloat = 56

    var body: some View {
        let status = PassStatus(certificate)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Pass.holder(certificate))
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(kindLine ?? detail.map { certificate.kind.title + " \u{00B7} " + $0 } ?? certificate.kind.title)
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
        .passCard { PassSurface(tint: status.isProblem ? status.accent : nil) }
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
            .opacity(showsSeal ? 1 : 0)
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
                + (status == .notThisPhone ? ", this \(Device.name) isn't in its profile" : "")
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
            Pass.shape.strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
        }
    }
}

/// Security-print rosette from the top-right corner: 18 rings, each a pair of gently waved lines half a wave
/// apart, so they weave like a banknote instead of reading as plain contour lines. 5 % white, drawn once.
struct Guilloche: View {
    var body: some View {
        Canvas(rendersAsynchronously: true) { ctx, size in
            let origin = Pass.rosetteCentre(in: size)
            let rings = 18, samples = 220
            let inner = size.width * 0.34, spacing = size.width * 0.052
            var path = Path()
            for ring in 0..<rings {
                let base = inner + CGFloat(ring) * spacing
                let amplitude = 1.2 + CGFloat(ring) * 0.12
                for phase in [0.0, Double.pi] {
                    // A quarter turn, from straight down to straight left of the origin.
                    for sample in 0...samples {
                        let angle = Double.pi / 2 + Double.pi / 2 * Double(sample) / Double(samples)
                        let r = base + amplitude * CGFloat(sin(angle * 44 + phase + Double(ring) * 0.5))
                        let point = CGPoint(x: origin.x + r * CGFloat(cos(angle)), y: origin.y + r * CGFloat(sin(angle)))
                        if sample == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
            }
            ctx.stroke(path, with: .color(.white.opacity(0.05)), lineWidth: 0.75)
        }
        .allowsHitTesting(false)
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
            Text("Add one to sign apps on this \(Device.name).")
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
        .passCard { PassSurface() }
    }
}
