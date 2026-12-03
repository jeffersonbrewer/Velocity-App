import Charts
import SwiftUI
import VelocityCore

/// The session at a glance: a bar per filmed set at its average rep velocity, each rep as a dot
/// joined in order (so the slowdown within the set shows), and the target zone shaded behind.
struct SessionVelocityChart: View {
    let sets: [SessionTotals.SetLine]
    let unit: WeightUnit
    var height: CGFloat = 190

    private struct Item: Identifiable { let id: Int; let line: SessionTotals.SetLine }
    private var items: [Item] {
        sets.enumerated().filter { !$0.element.repMVs.isEmpty }.map { Item(id: $0.offset + 1, line: $0.element) }
    }
    private var zone: ClosedRange<Double>? { items.compactMap(\.line.zone).first }
    private var mixedLifts: Bool { Set(items.map(\.line.liftName)).count > 1 }
    private var yTop: Double {
        let top = max(items.flatMap(\.line.repMVs).max() ?? 1, zone?.upperBound ?? 0)
        return (top * 1.18 * 10).rounded(.up) / 10
    }

    /// Where rep `r` of `n` sits across its set's bar.
    private func repX(_ set: Int, _ r: Int, _ n: Int) -> Double {
        n <= 1 ? Double(set) : Double(set) - 0.3 + 0.6 * Double(r) / Double(n - 1)
    }

    var body: some View {
        let items = items
        if items.isEmpty {
            EmptyView()
        } else {
            Chart {
                if let zone {
                    RectangleMark(xStart: .value("", 0.45), xEnd: .value("", Double(items.count) + 0.55),
                                  yStart: .value("Zone low", zone.lowerBound), yEnd: .value("Zone high", zone.upperBound))
                        .foregroundStyle(Theme.good.opacity(0.14))
                }
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    let x = Double(i + 1)
                    if let avg = it.line.avgMV {
                        RectangleMark(xStart: .value("Set", x - 0.4), xEnd: .value("Set", x + 0.4),
                                      yStart: .value("m/s", 0), yEnd: .value("m/s", avg))
                            .foregroundStyle(Theme.accent.opacity(0.35))
                            .cornerRadius(4)
                            .annotation(position: .top, spacing: 2) {
                                Text(Fmt.velocity(avg)).font(.caption2.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(Theme.accent)
                            }
                    }
                    ForEach(Array(it.line.repMVs.enumerated()), id: \.offset) { r, mv in
                        LineMark(x: .value("Rep", repX(i + 1, r, it.line.repMVs.count)), y: .value("m/s", mv),
                                 series: .value("Set", i))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        PointMark(x: .value("Rep", repX(i + 1, r, it.line.repMVs.count)), y: .value("m/s", mv))
                            .foregroundStyle(.white)
                            .symbolSize(16)
                    }
                }
            }
            .chartXScale(domain: 0.45...(Double(items.count) + 0.55))
            .chartYScale(domain: 0...yTop)
            .chartXAxis {
                AxisMarks(values: Array(1...items.count).map(Double.init)) { v in
                    AxisValueLabel(centered: false) {
                        if let x = v.as(Double.self), let it = items[safe: Int(x) - 1] {
                            VStack(spacing: 1) {
                                Text(mixedLifts ? "Set \(it.id) · \(String(it.line.liftName.prefix(10)))" : "Set \(it.id)")
                                    .foregroundStyle(.white)
                                Text("\(unit.format(kg: it.line.loadKg))×\(it.line.reps)")
                                if let p = it.line.meanPowerW { Text(String(format: "%.0f W", p)) }
                            }
                            .font(.caption2).monospacedDigit().foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel().foregroundStyle(Theme.muted)
                }
            }
            .frame(height: height)
            .accessibilityLabel("Average velocity by set: " + items.map { "set \($0.id) \(Fmt.velocity($0.line.avgMV ?? 0)) metres per second" }.joined(separator: ", "))
        }
    }
}

/// One session's totals, for the trend charts.
struct SessionTrendPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let volumeKg: Double
    let workJ: Double
    let isThis: Bool
}

/// Volume and work for the last few sessions of the same lift, this one highlighted.
struct SessionTrendCharts: View {
    let points: [SessionTrendPoint]
    let unit: WeightUnit
    var height: CGFloat = 90

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            mini("Volume (\(unit.rawValue))", points.map { Bar(point: $0, value: unit.fromKg($0.volumeKg)) }, "%.0f")
            if points.contains(where: { $0.workJ > 0 }) {
                mini("Work (kJ)", points.map { Bar(point: $0, value: $0.workJ / 1000) }, "%.1f")
            }
        }
    }

    private struct Bar: Identifiable {
        var id: Date { point.date }
        let point: SessionTrendPoint
        let value: Double
    }

    private func mini(_ title: String, _ bars: [Bar], _ format: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.muted)
            Chart(bars) { b in
                BarMark(x: .value("Date", b.point.date.formatted(.dateTime.month(.defaultDigits).day())), y: .value(title, b.value), width: .ratio(0.6))
                    .foregroundStyle(b.point.isThis ? Theme.accent : Theme.muted.opacity(0.45))
                    .cornerRadius(3)
                    .annotation(position: .top, spacing: 2) {
                        if b.point.isThis { Text(String(format: format, b.value)).font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.accent) }
                    }
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks { _ in AxisValueLabel().font(.system(size: 8)).foregroundStyle(Theme.muted) }
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity)
    }
}
