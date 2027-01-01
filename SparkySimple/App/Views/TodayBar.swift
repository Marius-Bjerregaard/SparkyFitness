import SparkyKit
import SwiftUI

/// Today in one calm line. Going past a goal only fills the bar.
struct TodayBar: View {
    let today: Today?
    let fast: Fast?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            metrics
            if let fast {
                TimelineView(.everyMinute) { context in
                    Label(fast.line(now: context.date), systemImage: "moon.stars")
                        .font(.caption)
                        .foregroundStyle(.quiet)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var metrics: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        return layout {
            Metric(name: "Kalorier", amount: today?.calories, unit: "kcal", format: whole)
            Metric(name: "Protein", amount: today?.protein, unit: "g", format: whole)
            Metric(name: "Vand", amount: today?.waterML, unit: "l") {
                ($0 / 1000).formatted(.number.precision(.fractionLength(1)))
            }
        }
    }

    private func whole(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }
}

private struct Metric: View {
    let name: LocalizedStringKey
    let amount: Today.Amount?
    let unit: String
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.caption)
                .foregroundStyle(.quiet)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(amount.map { format($0.value) } ?? "–")
                    .font(.title3.weight(.semibold))
                    .fontDesign(.rounded)
                    .contentTransition(.numericText())
                Text(goal)
                    .font(.caption)
                    .foregroundStyle(.quiet)
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Capsule()
                .fill(.tint.opacity(0.18))
                .frame(height: 5)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(.tint)
                            .frame(width: proxy.size.width * (amount?.progress ?? 0))
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth, value: amount)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(spoken)
    }

    private var goal: String {
        guard let amount, amount.goal > 0 else { return unit }
        return "/ \(format(amount.goal)) \(unit)"
    }

    private var spoken: String {
        guard let amount else { return "Ikke hentet endnu" }
        guard amount.goal > 0 else { return "\(format(amount.value)) \(unit)" }
        return "\(format(amount.value)) af \(format(amount.goal)) \(unit)"
    }
}

#Preview {
    TodayBar(
        today: Today(
            calories: .init(value: 1240, goal: 2000), protein: .init(value: 82, goal: 120),
            waterML: .init(value: 900, goal: 1900)),
        fast: Fast(start: .now.addingTimeInterval(-12_000), goal: .now.addingTimeInterval(45_600)))
}

extension ShapeStyle where Self == Color {
    /// For what matters less. The system's own grey is too faint for small text.
    static var quiet: Color { .primary.opacity(0.66) }
}
