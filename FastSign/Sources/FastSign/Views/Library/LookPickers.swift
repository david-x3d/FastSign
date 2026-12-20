import SwiftUI

/// The app page icon styles side by side, each drawn small with a stand-in icon in the current accent.
struct HeroStylePicker: View {
    let selection: Preferences.HeroStyle
    let choose: (Preferences.HeroStyle) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Preferences.HeroStyle.allCases, id: \.self) { style in
                let on = style == selection
                Button { choose(style) } label: {
                    VStack(spacing: 8) {
                        HeroStylePreview(style: style)
                            .frame(width: 54, height: 54)
                        Text(style.title)
                            .font(.caption2.weight(on ? .semibold : .regular))
                            .foregroundStyle(on ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .animation(Theme.snappy, value: selection)
    }
}

/// One style in miniature: the same treatment as ConfigureHero, scaled down.
private struct HeroStylePreview: View {
    let style: Preferences.HeroStyle

    private var tint: Color { Theme.lime }

    private func icon(_ side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
            .fill(LinearGradient(colors: [tint, tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .frame(width: side, height: side)
    }

    var body: some View {
        switch style {
        case .stack:
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(0.22 + Double(i) * 0.14))
                        .frame(width: 30, height: 30)
                        .transformEffect(CGAffineTransform(a: 1.08, b: -0.28, c: 0.49, d: 0.67, tx: 0, ty: 0))
                        .offset(x: -6, y: 16 - CGFloat(i) * 5)
                }
                icon(30)
                    .transformEffect(CGAffineTransform(a: 1.08, b: -0.28, c: 0.49, d: 0.67, tx: 0, ty: 0))
                    .offset(x: -6, y: 4)
            }
        case .flat:
            icon(34).shadow(color: tint.opacity(0.45), radius: 6, y: 4)
        case .glow:
            ZStack {
                icon(30).scaleEffect(1.4).blur(radius: 9).opacity(0.7)
                icon(30)
            }
        case .reflection:
            VStack(spacing: 2) {
                icon(28)
                icon(28)
                    .scaleEffect(x: 1, y: -1)
                    .frame(height: 11, alignment: .top)
                    .clipped()
                    .mask { LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom) }
                    .opacity(0.3)
            }
            .offset(y: 5)
        case .compact:
            HStack(spacing: 5) {
                icon(20)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(Color.primary.opacity(0.5)).frame(width: 22, height: 4)
                    Capsule().fill(Color.primary.opacity(0.25)).frame(width: 15, height: 4)
                }
            }
        }
    }
}

/// The accent swatches; the picked one wears a ring.
struct AccentPicker: View {
    let selection: Preferences.Accent
    let choose: (Preferences.Accent) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Preferences.Accent.allCases, id: \.self) { accent in
                let on = accent == selection
                Button { choose(accent) } label: {
                    Circle()
                        .fill(accent.fill)
                        .frame(width: 30, height: 30)
                        .padding(4)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(on ? 0.9 : 0), lineWidth: 2))
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accent.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .animation(Theme.snappy, value: selection)
    }
}
