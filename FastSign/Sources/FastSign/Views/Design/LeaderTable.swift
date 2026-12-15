import SwiftUI

/// Instrument's table: SF label, dotted leader, Plex Mono value, mark in a fixed trailing column.
struct LeaderRow<Mark: View>: View {
    let label: String
    var value: String = ""
    var emphasised = false
    var dimmed = false
    var detail: String? = nil
    @ViewBuilder var mark: () -> Mark

    static var markColumn: CGFloat { 22 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(emphasised ? .body.weight(.semibold) : .body)
                    .foregroundStyle(dimmed ? .tertiary : .primary)
                    .lineLimit(1)
                    .layoutPriority(2)
                DottedLeader()
                    .frame(height: 2)
                    .frame(minWidth: 12)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 1 }
                Text(value)
                    .font(Mono.font(.body))
                    .foregroundStyle(dimmed ? .tertiary : .secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .layoutPriority(1)
                mark()
                    .frame(width: Self.markColumn, alignment: .trailing)
            }
            .frame(minHeight: 44)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, Self.markColumn + 8)
                    .padding(.bottom, 8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension LeaderRow where Mark == EmptyView {
    init(label: String, value: String = "", emphasised: Bool = false, dimmed: Bool = false, detail: String? = nil) {
        self.init(label: label, value: value, emphasised: emphasised, dimmed: dimmed, detail: detail) { EmptyView() }
    }
}

struct DottedLeader: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 5
            var x = size.width
            // Draw from the trailing edge so dots line up under each other across rows.
            while x > 1 {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: size.height / 2 - 0.75, width: 1.5, height: 1.5)),
                         with: .color(Theme.hairline))
                x -= step
            }
        }
        .accessibilityHidden(true)
    }
}

/// The trailing mark for a pre-flight check level.
struct CheckMark: View {
    let level: PreflightCheck.Level

    var body: some View {
        Group {
            switch level {
            case .ok:
                Image(systemName: "checkmark").foregroundStyle(.secondary)
            case .info:
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            case .warning:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .blocker:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.failure)
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .accessibilityLabel(level.rawValue)
    }
}

/// A run of pre-flight checks: blockers first as one short line with their fix, then the table.
struct PreflightTable: View {
    let checks: [PreflightCheck]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(checks.filter { $0.level == .blocker }) { BlockerLine(check: $0) }
            ForEach(checks.filter { $0.level != .blocker }) { check in
                LeaderRow(label: check.label, value: check.value,
                          detail: check.level == .ok ? nil : check.detail) {
                    CheckMark(level: check.level)
                }
            }
        }
    }
}

/// A blocker in one line: what's wrong in a few words, and the one thing to do about it when there is one.
/// The engine's full sentence stays available to VoiceOver as the hint.
struct BlockerLine: View {
    @Environment(AppModel.self) private var model
    let check: PreflightCheck

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.failure)
                .accessibilityHidden(true)
            Text(Self.short(check))
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            if let fix = Self.fix(check) {
                Button(fix) { model.showCertificateSheet = true }
                    .font(.subheadline.weight(.semibold))
                    .controlSize(.small)
                    .glassAction()
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityHint(check.detail ?? "")
    }

    static func short(_ c: PreflightCheck) -> String {
        switch c.id {
        case "cert.device": "This certificate isn't for this \(Device.name)"
        case "cert.none": "No certificate yet"
        case "cert.expiry": "Certificate expired"
        case "cert.revoked": "Certificate revoked by Apple"
        case "app.encrypted": "This IPA is still encrypted"
        case "app.minOS": "Needs iOS \(c.value)"
        case "device.space": "Not enough free space"
        case "server.reachable": c.value == "Offline" ? "You're offline" : "FastSign's install server can't be reached"
        case "app.bundleID": "Would replace FastSign itself"
        default: c.value.isEmpty ? c.label : "\(c.label): \(c.value)"
        }
    }

    /// Only fixes FastSign can start itself: all of them are a certificate change.
    static func fix(_ c: PreflightCheck) -> String? {
        switch c.id {
        case "cert.device", "app.bundleID": "Change"
        case "cert.none": "Add"
        case "cert.expiry", "cert.revoked": "Replace"
        default: nil
        }
    }
}

extension Array where Element == PreflightCheck {
    var worst: PreflightCheck.Level {
        if contains(where: { $0.level == .blocker }) { return .blocker }
        if contains(where: { $0.level == .warning }) { return .warning }
        if contains(where: { $0.level == .info }) { return .info }
        return .ok
    }
}

/// Three-or-four fact strip (TestFlight): label on top, value below, hairline dividers.
struct FactStrip: View {
    struct Fact: Identifiable {
        var id: String { label }
        let label: String
        let value: String
        var mono = true
    }
    let facts: [Fact]
    var fill: Color = Theme.card

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                if index > 0 {
                    Rectangle().fill(Theme.hairline.opacity(0.6)).frame(width: 0.5, height: 30)
                }
                VStack(spacing: 4) {
                    Text(fact.label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Group {
                        if fact.mono {
                            Text(fact.value).font(Mono.font(.body, weight: .medium))
                        } else {
                            Text(fact.value).font(.body.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
        .background(fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
