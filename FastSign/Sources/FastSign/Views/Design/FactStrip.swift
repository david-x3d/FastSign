import SwiftUI

/// A strip of three or four facts: label on top, value below, hairline dividers.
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
