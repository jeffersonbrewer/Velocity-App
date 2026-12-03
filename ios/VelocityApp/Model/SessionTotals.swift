import Foundation
import VelocityCore

/// Totals for a finished session, worked out from its sets: volume (load × reps), mechanical work on
/// the bar and average power, set by set and for the session.
struct SessionTotals {
    struct SetLine: Identifiable {
        var id = UUID()
        var liftName: String
        var loadKg: Double
        var reps: Int
        /// Average of the reps' mean concentric power on the bar (W). Nil for sets logged by hand.
        var meanPowerW: Double?
        var filmed: Bool
        /// Each rep's mean concentric velocity in order (m/s). Empty for sets logged by hand.
        var repMVs: [Double] = []
        /// The set's target mean-velocity zone, when it had one.
        var zone: ClosedRange<Double>?
        var avgMV: Double? { repMVs.isEmpty ? nil : repMVs.reduce(0, +) / Double(repMVs.count) }
    }

    var sets: [SetLine] = []
    var mainVolumeKg = 0.0
    var accessoryVolumeKg = 0.0
    /// Concentric work on the bar over all filmed reps (J): each rep's mean power × its concentric time.
    var workJ = 0.0
    var concentricSeconds = 0.0
    var bodyMassKg: Double?

    var totalVolumeKg: Double { mainVolumeKg + accessoryVolumeKg }
    /// Average power over every filmed rep's concentric phase (W).
    var meanPowerW: Double? { concentricSeconds > 0 ? workJ / concentricSeconds : nil }
    func relative(_ w: Double?) -> Double? {
        guard let w, let bm = bodyMassKg, bm > 0 else { return nil }
        return w / bm
    }

    init(_ d: SessionDebrief, sets lookup: (UUID) -> AnalyzedSet?) {
        let bm = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
        bodyMassKg = bm > 0 ? bm : nil
        for lift in [d] + (d.otherLifts ?? []) {
            var lines: [SetLine] = []
            for s in lift.setIDs.compactMap(lookup) {
                guard let m = s.analysis.setMetrics, m.repCount > 0 else { continue }
                let load = s.analysis.input.loadKg
                lines.append(SetLine(liftName: lift.liftName, loadKg: load, reps: m.repCount,
                                     meanPowerW: m.reps.isEmpty ? nil : m.meanPower, filmed: true,
                                     repMVs: m.reps.map(\.meanVelocity).filter(\.isFinite),
                                     zone: s.analysis.input.targetMeanVelocity))
                mainVolumeKg += load * Double(m.repCount)
                for r in m.reps where r.meanPower.isFinite && r.concentricDuration.isFinite {
                    workJ += r.meanPower * r.concentricDuration
                    concentricSeconds += r.concentricDuration
                }
            }
            for m in lift.manual {
                lines.append(SetLine(liftName: lift.liftName, loadKg: m.loadKg, reps: m.reps, meanPowerW: nil, filmed: false))
                mainVolumeKg += m.loadKg * Double(m.reps)
            }
            // Reps the camera missed, at the average load of the lift's filmed sets.
            if let added = lift.addedReps, added > 0 {
                let filmed = lines.filter(\.filmed)
                if !filmed.isEmpty { mainVolumeKg += Double(added) * filmed.map(\.loadKg).reduce(0, +) / Double(filmed.count) }
            }
            sets += lines
        }
        for a in d.accessories ?? [] {
            accessoryVolumeKg += a.usedKg * Double(a.reps.reduce(0, +)) * (a.eachHand ? 2 : 1)
        }
    }
}
