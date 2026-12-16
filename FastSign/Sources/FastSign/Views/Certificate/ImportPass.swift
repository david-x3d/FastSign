import SwiftUI

/// One of the two file fields along the blank pass's foot (Certificate, Profile).
struct PassField: Identifiable {
    enum Mark { case add, done, locked, failed }
    var label: String
    var value: String
    var mark: Mark
    /// The field FastSign is asking for: an 8 % white well around it.
    var wanted = false
    var action: (() -> Void)?
    var id: String { label }

    var accessibilityValue: String {
        switch mark {
        case .add: "not added"
        case .done: value + ", added"
        case .locked: "locked, needs its password"
        case .failed: value + ", doesn't work"
        }
    }
}

/// One of the four checks along the foot (Pair, This iPhone, Apple, Expiry).
struct PassCheck: Identifiable {
    enum State { case running, passed, failed, skipped, unknown }
    var label: String
    var word: String
    var state: State
    var id: String { label }

    static func running(_ label: String, _ word: String = "Checking") -> PassCheck { .init(label: label, word: word, state: .running) }
    static func passed(_ label: String, _ word: String) -> PassCheck { .init(label: label, word: word, state: .passed) }
    static func failed(_ label: String, _ word: String) -> PassCheck { .init(label: label, word: word, state: .failed) }
    static func skipped(_ label: String) -> PassCheck { .init(label: label, word: "Skipped", state: .skipped) }
    static func unknown(_ label: String) -> PassCheck { .init(label: label, word: "Unknown", state: .unknown) }
}

/// The unprinted Library pass: #121214, a 14 % rim, guilloche at half ink, the seal in outline.
/// Same footprint and insets as CertificatePass, so the print can swap one for the other without a jump.
struct BlankPass<Foot: View>: View {
    /// nil: "Your certificate" in tertiary, a pass nobody has filled in yet.
    var title: String?
    var subtitle: String
    var alert = false
    /// Files are being dragged over the sheet.
    var targeted = false
    /// The title block's height (the empty sheet's sleeve leaves it showing).
    var onHeader: ((CGFloat) -> Void)? = nil
    @ViewBuilder var foot: () -> Foot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title ?? "Your certificate")
                        .font(.title2.bold())
                        .foregroundStyle(title == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Image(systemName: alert ? "exclamationmark.circle.fill" : "checkmark.seal")
                    .font(.system(size: 24))
                    .symbolRenderingMode(alert ? .palette : .monochrome)
                    .foregroundStyle(alert ? AnyShapeStyle(Color.black) : AnyShapeStyle(.tertiary),
                                     AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeader?($0) }
            Spacer(minLength: 24)
            foot()
        }
        .padding(Theme.margin)
        .passCard { BlankSurface(targeted: targeted) }
        .accessibilityElement(children: .contain)
    }
}

private struct BlankSurface: View {
    var targeted = false
    var body: some View {
        ZStack {
            Color(red: 18 / 255, green: 18 / 255, blue: 20 / 255)
            Guilloche().opacity(0.5)
            if targeted { Color.white.opacity(0.06) }
            Pass.shape
                .strokeBorder(.white.opacity(targeted ? 0.4 : 0.14), lineWidth: targeted ? 1 : 0.5)
        }
        .animation(Theme.snappy, value: targeted)
    }
}

/// Certificate and Profile side by side; stacked once large text would truncate them.
struct PassFieldRow: View {
    let fields: [PassField]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Whole names side by side; else side by side truncated in the middle; at accessibility sizes, stacked
        // and wrapped so nothing is cut.
        ViewThatFits(in: .horizontal) {
            columns(fixed: true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(fields) { cell($0, oneLine: false, fixed: false).frame(maxWidth: .infinity, alignment: .leading) }
                }
            } else {
                columns(fixed: false)
            }
        }
        // Each field carries 8 pt of padding for its well, so the text still sits on the pass's 16 pt inset.
        .padding(-8)
    }

    private func columns(fixed: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(fields) { cell($0, oneLine: true, fixed: fixed).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    @ViewBuilder private func cell(_ field: PassField, oneLine: Bool, fixed: Bool) -> some View {
        let well = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let content = VStack(alignment: .leading, spacing: 2) {
            Text(field.label)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group {
                    switch field.mark {
                    case .add: Image(systemName: "plus")
                    case .done: Image(systemName: "checkmark")
                    case .locked: Image(systemName: "lock.fill")
                    case .failed: Image(systemName: "xmark").foregroundStyle(Pass.red)
                    }
                }
                .font(.subheadline.weight(.semibold))
                Text(field.value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(field.mark == .failed ? AnyShapeStyle(Pass.red) : AnyShapeStyle(.primary))
                    .lineLimit(oneLine ? 1 : 3)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: fixed, vertical: false)
            }
        }
        .padding(8)
        .frame(minHeight: 44, alignment: .topLeading)
        .frame(maxWidth: oneLine ? nil : .infinity, alignment: .leading)
        .background {
            if field.wanted { well.fill(.white.opacity(0.08)) }
        }
        .contentShape(well)

        if let action = field.action {
            spoken(Button(action: action) { content }.buttonStyle(PressScale()), field)
                .accessibilityHint(field.mark == .add ? "Choose a file" : "")
        } else {
            spoken(content, field)
        }
    }

    private func spoken(_ view: some View, _ field: PassField) -> some View {
        view
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(field.label)
            .accessibilityValue(field.accessibilityValue)
    }
}

/// The four checks as Wallet-style fields: four columns, then two by two, then a list at the largest sizes.
struct PassCheckRow: View {
    let checks: [PassCheck]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(checks) { cell($0).frame(maxWidth: .infinity, alignment: .leading) }
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 12) {
                GridRow { cell(checks[0]); cell(checks[1]) }
                GridRow { cell(checks[2]); cell(checks[3]) }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(checks) { cell($0, wraps: true) }
            }
        }
    }

    private func cell(_ check: PassCheck, wraps: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(check.label)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: !wraps, vertical: false)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                glyph(check.state)
                Text(check.word)
                    .font(.subheadline.weight(check.state == .skipped ? .regular : .semibold))
                    .foregroundStyle(color(check.state))
                    .lineLimit(wraps ? nil : 1)
                    .fixedSize(horizontal: !wraps, vertical: false)
                    .contentTransition(.opacity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(check.label)
        .accessibilityValue(accessibilityValue(check))
    }

    @ViewBuilder private func glyph(_ state: PassCheck.State) -> some View {
        switch state {
        case .running:
            ProgressView().controlSize(.mini).tint(.secondary)
        case .passed:
            Image(systemName: "checkmark").font(.footnote.weight(.bold))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .failed:
            Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Pass.red)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .unknown:
            Image(systemName: "minus").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
        case .skipped:
            EmptyView()
        }
    }

    private func color(_ state: PassCheck.State) -> AnyShapeStyle {
        switch state {
        case .failed: AnyShapeStyle(Pass.red)
        case .skipped, .unknown: AnyShapeStyle(.tertiary)
        case .running, .passed: AnyShapeStyle(.primary)
        }
    }

    private func accessibilityValue(_ check: PassCheck) -> String {
        switch check.state {
        case .running: "checking"
        case .passed: check.word + ", passed"
        case .failed: check.word + ", failed"
        case .skipped: "skipped"
        case .unknown: check.word
        }
    }
}

/// The recap under a printed pass: four small ticks.
struct CheckRecap: View {
    let items: [(label: String, ok: Bool?)]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { ForEach(items, id: \.label, content: entry) }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow { entry(items[0]); entry(items[1]) }
                GridRow { entry(items[2]); entry(items[3]) }
            }
            VStack(alignment: .leading, spacing: 8) { ForEach(items, id: \.label, content: entry) }
        }
        .accessibilityElement(children: .combine)
    }

    private func entry(_ item: (label: String, ok: Bool?)) -> some View {
        let passed = item.ok == true
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: passed ? "checkmark" : "minus")
                .font(.caption.weight(.bold))
                .foregroundStyle(passed ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .accessibilityLabel(passed ? "passed" : "not checked")
            Text(item.label)
                .font(.subheadline)
                .foregroundStyle(passed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                .fixedSize()
        }
    }
}

/// One plain line and its one fix.
struct ImportErrorLine: View {
    let line: String
    let fix: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Pass.red)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(line)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(fix)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Problem: \(line). \(fix)")
    }
}

/// Another certificate in the choose deck: an 88 pt strip whose top 64 shows above the pass in front.
struct CandidateStrip: View {
    let candidate: CertificateCandidate

    var body: some View {
        let days = Fmt.days(until: candidate.expires)
        let usable = candidate.blocker == nil
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(candidate.holder)
                    .font(.title2.bold())
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(usable ? AnyShapeStyle(.secondary) : AnyShapeStyle(Pass.red))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text("\(days)")
                    .font(Mono.font(.title2))
                Text(days == 1 ? "day" : "days")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, 14)
        .padding(.bottom, 24 + 8)   // the 24 the next card covers, plus 8
        .frame(maxWidth: .infinity, minHeight: Pass.stripHeight, alignment: .topLeading)
        .background {
            ZStack {
                Color(red: 30 / 255, green: 30 / 255, blue: 32 / 255)
                RadialGradient(colors: [.white.opacity(0.05), .clear], center: .topLeading, startRadius: 0, endRadius: 300)
                Pass.shape.strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
            }
        }
        .clipShape(Pass.shape)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(candidate.holder), \(subtitle), \(days) days left")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(usable ? "Puts this one in front" : "")
    }

    private var subtitle: String {
        if candidate.blocker != nil { return candidate.kind.title + " \u{00B7} Can't be used here" }
        return [candidate.kind.title, candidate.kind.pickReason].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }
}
