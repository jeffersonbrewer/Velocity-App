import SwiftUI
import UIKit
import VelocityCore

/// A one-page summary of a session debrief, rendered to an image or a PDF for sharing by text.
struct DebriefShareCard: View {
    let debrief: SessionDebrief
    let totals: SessionTotals
    var trend: [SessionTrendPoint] = []
    let unit: WeightUnit
    /// The client's name when a coach shares an athlete's session.
    var athlete: String? = nil

    private var lifts: [SessionDebrief] { [debrief] + (debrief.otherLifts ?? []) }

    var body: some View {
        let d = debrief
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let athlete { Text(athlete).font(.headline).foregroundStyle(.white) }
                Text("\(d.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())) · \(d.dayName) · Week \(d.week) of \(d.weeks)")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Text(DebriefText.verdict(d)).font(.title3.weight(.bold)).foregroundStyle(.white)
                if let r = d.readiness {
                    Text("Readiness: \(r.rawValue)\(d.readinessDelta.map { String(format: " (%+.2f m/s vs profile)", $0) } ?? "")")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                }
            }

            if totals.sets.contains(where: { !$0.repMVs.isEmpty }) {
                box {
                    Text("Velocity by set").font(.headline).foregroundStyle(.white)
                    SessionVelocityChart(sets: totals.sets, unit: unit, height: 170)
                    Text("Bars: set average · dots: each rep in order\(totals.sets.contains { $0.zone != nil } ? " · green: target zone" : "")")
                        .font(.caption2).foregroundStyle(Theme.muted)
                }
            }

            ForEach(lifts) { l in
                box {
                    Text("\(l.liftName) · \(l.goal.rawValue)").font(.headline).foregroundStyle(.white)
                    line("Sets × reps", "\(l.mainSetCount) sets, \(l.totalReps) reps")
                    if let top = l.topLoadKg { line("Top load", "\(unit.format(kg: top)) \(unit.rawValue)") }
                    line("Best rep", l.bestMV.map { "\(Fmt.velocity($0)) m/s" } ?? "–")
                    line("Avg velocity loss", Fmt.percent(l.avgLossPct))
                    line("Estimated 1RM", "\(unit.format(kg: l.oneRmKg)) \(unit.rawValue)")
                }
            }

            box {
                Text("Session totals").font(.headline).foregroundStyle(.white)
                line("Volume", "\(unit.format(kg: unit.roundedToStep(kg: totals.totalVolumeKg))) \(unit.rawValue)")
                if totals.workJ > 0 { line("Work on the bar", String(format: "%.1f kJ", totals.workJ / 1000)) }
                if let p = totals.meanPowerW {
                    line("Avg power", String(format: "%.0f W", p) + (totals.relative(p).map { String(format: " · %.2f W/kg", $0) } ?? ""))
                }
                if trend.count >= 2 {
                    Text("Last \(trend.count) sessions of this lift").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    SessionTrendCharts(points: trend, unit: unit, height: 70)
                }
                ForEach(Array(totals.sets.enumerated()), id: \.offset) { i, s in
                    line("Set \(i + 1)\(lifts.count > 1 ? " · \(s.liftName)" : "")",
                         "\(unit.format(kg: s.loadKg)) × \(s.reps)" + (s.meanPowerW.map { String(format: " · %.0f W", $0) } ?? ""))
                }
            }

            if let acc = d.accessories?.filter({ !$0.reps.isEmpty }), !acc.isEmpty {
                box {
                    Text("Accessories").font(.headline).foregroundStyle(.white)
                    ForEach(Array(acc.enumerated()), id: \.offset) { _, a in
                        line(a.name, (a.usedKg > 0 ? "\(unit.format(kg: a.usedKg)) \(unit.rawValue) × " : "") + a.reps.map(String.init).joined(separator: ", "))
                    }
                }
            }

            Text("Velocity · camera-based velocity tracking").font(.caption2).foregroundStyle(Theme.muted)
        }
        .padding(20)
        .frame(width: 400, alignment: .leading)
        .background(Theme.background)
    }

    private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { c() }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(.white).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

enum DebriefShare {
    private static func fileURL(_ d: SessionDebrief, ext: String, athlete: String?) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let name = "Velocity session \(athlete.map { "\($0) " } ?? "")\(f.string(from: d.date)) \(d.dayName).\(ext)".replacingOccurrences(of: "/", with: "-")
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    @MainActor
    private static func renderer(_ d: SessionDebrief, totals: SessionTotals, trend: [SessionTrendPoint], unit: WeightUnit, athlete: String?) -> ImageRenderer<some View> {
        let r = ImageRenderer(content: DebriefShareCard(debrief: d, totals: totals, trend: trend, unit: unit, athlete: athlete).environment(\.colorScheme, .dark))
        r.scale = 3
        return r
    }

    /// A PNG file of the summary, or nil if it couldn't be drawn.
    @MainActor
    static func image(_ d: SessionDebrief, totals: SessionTotals, trend: [SessionTrendPoint] = [], unit: WeightUnit, athlete: String? = nil) -> URL? {
        guard let img = renderer(d, totals: totals, trend: trend, unit: unit, athlete: athlete).uiImage, let data = img.pngData() else { return nil }
        let url = fileURL(d, ext: "png", athlete: athlete)
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return url
    }

    /// A one-page PDF of the summary, or nil if it couldn't be drawn.
    @MainActor
    static func pdf(_ d: SessionDebrief, totals: SessionTotals, trend: [SessionTrendPoint] = [], unit: WeightUnit, athlete: String? = nil) -> URL? {
        let url = fileURL(d, ext: "pdf", athlete: athlete)
        var ok = false
        renderer(d, totals: totals, trend: trend, unit: unit, athlete: athlete).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            ok = true
        }
        return ok ? url : nil
    }
}

/// The system share sheet (Messages, Mail, Files, ...).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
