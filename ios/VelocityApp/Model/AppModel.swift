import Foundation
import Observation
import VelocityCore

enum AppTab: Hashable { case today, history, program, athletes, settings }

/// Whether a set counts toward the strength profile.
enum SetType: String, CaseIterable, Identifiable, Codable {
    case working = "Working"
    case profileTest = "Profile test"
    case maxSingle = "Max single"
    var id: String { rawValue }
}

/// One analyzed set.
struct AnalyzedSet: Identifiable {
    var id: UUID
    var date: Date
    var clipName: String
    var setType: SetType
    var analysis: SetAnalysis

    init(id: UUID = UUID(), date: Date, clipName: String, setType: SetType, analysis: SetAnalysis) {
        self.id = id; self.date = date; self.clipName = clipName; self.setType = setType; self.analysis = analysis
    }

    var exerciseID: String { analysis.input.exercise.id }
    var record: SetRecord { SetRecord(id: id, date: date, setType: setType.rawValue, clipName: clipName, analysis: analysis) }

    init?(record: SetRecord) {
        guard let a = try? record.analysis() else { return nil }
        self.init(id: record.id, date: record.date, clipName: record.clipName,
                  setType: SetType(rawValue: record.setType) ?? .working, analysis: a)
    }
}

/// What each exercise remembers: its last load, target zone and fatigue cutoff.
struct ExercisePrefs: Codable, Equatable {
    var loadKg: Double = 60
    var targetLow: Double?        // m/s
    var targetHigh: Double?       // m/s
    var lossCutoffPct: Double?    // nil: use the default in Settings
    var editedMvt: Double?        // lifter's replacement for the group-default 1RM velocity, m/s
    var knownOneRmKg: Double?     // a 1RM the lifter entered by hand (tested outside the app)
    var knownOneRmDate: Date?

    var targetZone: ClosedRange<Double>? {
        guard let lo = targetLow, let hi = targetHigh, lo < hi else { return nil }
        return lo...hi
    }
}

@Observable
final class AppModel {
    /// Every saved set, newest first.
    var sets: [AnalyzedSet] = []
    var prefs: [String: ExercisePrefs] = [:] { didSet { savePrefs() } }
    var currentExerciseID: String {
        didSet { AthleteSettingsFile.update(root) { $0.lastExercise = currentExerciseID } }
    }
    var loaded = false
    /// Type for the next set recorded or analyzed. Stays until changed, so a whole ramp can be tagged.
    var nextSetType: SetType = .working
    /// Rep cap for the next recorded set (from the program or a profile-test step), cued live.
    var nextSetRepCap: Int?
    /// A program session's cutoff and zone for its main lift, used while its camera is open
    /// without changing the lift's own targets on Today.
    var sessionTargets: SessionTargets?
    /// The rest timer between sets, shown on the camera and session screens without blocking them.
    var rest: RestTimerState?
    var selectedTab: AppTab = .today
    /// The training block being followed, if any.
    var program: Program? { didSet { ProgramStore.save(program, root) } }
    /// Debriefs of finished program sessions, newest first.
    var debriefs: [SessionDebrief] { didSet { DebriefStore.save(debriefs, root) } }
    /// Main-lift sets logged by hand (no video), for when the camera can't track.
    var manualSets: [ManualSet] { didSet { ManualSetStore.save(manualSets, root) } }

    /// The athlete's data folder. Everything this model saves goes here, so a set still being
    /// analyzed when the coach switches athletes lands with the athlete who lifted it.
    let root: URL
    let store: SetStore
    /// Owns the athlete list, backups and switching.
    weak var coach: Coach?
    /// The client this model is for (nil for the phone's owner), shown in Calendar events.
    var clientName: String?

    init(root: URL = AthleteFolders.support) {
        self.root = root
        store = SetStore(folder: root.appendingPathComponent("Sets", isDirectory: true))
        program = ProgramStore.load(root)
        debriefs = DebriefStore.load(root)
        manualSets = ManualSetStore.load(root)
        let file = AthleteSettingsFile.load(root)
        let isOwnerFolder = root.standardizedFileURL == AthleteFolders.support.standardizedFileURL
        // Before 0.22 the lifter's exercise settings and last exercise lived in UserDefaults.
        currentExerciseID = file.lastExercise
            ?? (isOwnerFolder ? UserDefaults.standard.string(forKey: SettingsKey.lastExercise) : nil)
            ?? "trap_bar_deadlift"
        if let p = file.prefs {
            prefs = p
        } else if isOwnerFolder, let data = UserDefaults.standard.data(forKey: SettingsKey.exercisePrefs),
                  let p = try? JSONDecoder().decode([String: ExercisePrefs].self, from: data) {
            prefs = p
        }
        let store = self.store
        Task.detached(priority: .userInitiated) {
            let loaded = store.loadAll().compactMap(AnalyzedSet.init(record:))
            await MainActor.run {
                self.sets = loaded
                self.loaded = true
            }
        }
    }

    // MARK: Sets

    func add(_ set: AnalyzedSet) {
        sets.insert(set, at: 0)
        persist(set)
        var p = prefs(for: set.exerciseID)
        p.loadKg = set.analysis.input.loadKg
        prefs[set.exerciseID] = p
    }

    func update(_ set: AnalyzedSet) {
        if let i = sets.firstIndex(where: { $0.id == set.id }) { sets[i] = set }
        persist(set)
    }

    func delete(_ id: UUID) {
        sets.removeAll { $0.id == id }
        store.delete(id)
    }

    func set(_ id: UUID) -> AnalyzedSet? { sets.first { $0.id == id } }

    func changeType(of id: UUID, to type: SetType) {
        guard var s = set(id), s.setType != type else { return }
        s.setType = type
        update(s)
    }

    private func persist(_ set: AnalyzedSet) {
        let record = set.record
        let store = self.store
        Task.detached(priority: .utility) { try? store.save(record) }
    }

    // MARK: Sessions (one per day)

    func sets(on day: Date) -> [AnalyzedSet] {
        sets.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    /// Days that have sets, newest first.
    var sessionDays: [Date] {
        var seen = Set<Date>()
        var out: [Date] = []
        for s in sets {
            let d = Calendar.current.startOfDay(for: s.date)
            if seen.insert(d).inserted { out.append(d) }
        }
        return out
    }

    /// Exercises with saved sets, most recently used first.
    var usedExerciseIDs: [String] {
        var seen = Set<String>()
        return sets.map(\.exerciseID).filter { seen.insert($0).inserted }
    }

    /// Chips on the Today screen: the current exercise, then recently used ones.
    var quickExerciseIDs: [String] {
        var ids = usedExerciseIDs
        if !ids.contains(currentExerciseID) { ids.insert(currentExerciseID, at: 0) }
        return Array(ids.prefix(8))
    }

    // MARK: Strength profile

    /// The exercise's profile from its Profile test and Max single sets only.
    func profile(for id: String) -> StrengthProfile {
        AppModel.profile(for: id, sets: sets, editedMvt: prefs(for: id).editedMvt)
    }

    /// A profile from any athlete's sets, for the coach's athlete list.
    static func profile(for id: String, sets: [AnalyzedSet], editedMvt: Double?) -> StrengthProfile {
        let ex = ExerciseCatalog.exercise(id: id)
        let tagged: [ProfileSet] = sets.compactMap { s in
            guard s.exerciseID == id, s.setType != .working, let m = s.analysis.setMetrics, m.repCount > 0 else { return nil }
            return ProfileSet(date: s.date, loadKg: m.loadKg, bestMeanVelocity: m.bestMeanVelocity,
                              slowestMeanVelocity: m.reps.map(\.meanVelocity).min() ?? m.bestMeanVelocity,
                              isMaxSingle: s.setType == .maxSingle)
        }
        return StrengthProfile.build(sets: tagged, defaultMvt: ex?.defaultMvt, editedMvt: editedMvt,
                                     allowsOneRm: ex?.allowsOneRm ?? true)
    }

    /// Readiness from today's first set of the exercise, compared with its profile.
    func readinessToday(for id: String) -> (set: AnalyzedSet, expected: Double, delta: Double, reading: Readiness)? {
        guard let first = sets(on: Date()).last(where: { $0.exerciseID == id }),
              let m = first.analysis.setMetrics, m.repCount > 0 else { return nil }
        let p = profile(for: id)
        // A profile test done today is the reference itself, so it can't also be the check.
        if let d = p.testDate, Calendar.current.isDateInToday(d) { return nil }
        guard let r = p.readiness(loadKg: m.loadKg, bestMeanVelocity: m.bestMeanVelocity) else { return nil }
        return (first, r.expected, r.delta, r.reading)
    }

    // MARK: Per-exercise settings

    func prefs(for id: String) -> ExercisePrefs {
        if let p = prefs[id] { return p }
        // A new exercise starts from the last load used on any exercise.
        // With no sets yet (a new athlete), start at 60 kg on the plate step: 135 lb, not 132.28.
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: SettingsKey.unit) ?? "lb") ?? .lb
        return ExercisePrefs(loadKg: sets.first?.analysis.input.loadKg ?? (unit == .lb ? unit.toKg(135) : 60))
    }

    func lossCutoff(for id: String) -> Double? {
        if let t = sessionTargets, t.exerciseID == id { return t.lossCutoffPct.flatMap { $0 > 0 ? $0 : nil } }
        let global = UserDefaults.standard.object(forKey: SettingsKey.velocityLossCutoff) as? Double ?? 20
        let v = prefs(for: id).lossCutoffPct ?? global
        return v > 0 ? v : nil
    }

    func targetZone(for id: String) -> ClosedRange<Double>? {
        if let t = sessionTargets, t.exerciseID == id { return t.zone }
        return prefs(for: id).targetZone
    }

    func setInput(exerciseID id: String, loadKg: Double) -> SetInput {
        let ex = ExerciseCatalog.exercise(id: id) ?? ExerciseCatalog.all[0]
        let bm = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
        return SetInput(exercise: ex, loadKg: loadKg, bodyMassKg: bm > 0 ? bm : nil,
                        velocityLossThresholdPct: lossCutoff(for: id), targetMeanVelocity: targetZone(for: id))
    }

    private func savePrefs() {
        let p = prefs
        AthleteSettingsFile.update(root) { $0.prefs = p }
    }
}

/// Keys and defaults for settings stored with @AppStorage.
enum SettingsKey {
    static let unit = "unit"                       // WeightUnit raw value
    static let bodyMassKg = "bodyMassKg"           // 0 = not set
    static let cutoffHz = "cutoffHz"
    static let plateDiameterCm = "plateDiameterCm"
    static let tiltCorrection = "tiltCorrection"
    static let velocityLossCutoff = "velocityLossCutoff"  // percent, default for exercises without their own
    static let lastExercise = "lastExercise"
    static let keepSetVideos = "keepSetVideos"     // save recorded sets to Photos
    static let liveCues = "liveCues"               // tones during the set (default on)
    static let speakReps = "speakReps"             // say each rep's velocity (default off)
    static let dimWhileRecording = "dimWhileRecording"  // dim the screen during a set (default on)
    static let autoStop = "autoStop"               // stop recording once the bar is still after a rep (default on)
    static let autoStopSeconds = "autoStopSeconds" // how long still, default 3 s

    /// Seconds of stillness after the last rep that end the recording, or nil when auto-stop is off.
    static func autoStopSeconds(_ d: UserDefaults = .standard) -> Double? {
        guard d.object(forKey: autoStop) as? Bool ?? true else { return nil }
        return d.object(forKey: autoStopSeconds) as? Double ?? 3
    }
    static let exercisePrefs = "exercisePrefs"     // JSON [exercise id: ExercisePrefs]
    static let analyzeEveryFrame = "analyzeEveryFrame"  // analyze at the full 240 fps (default off: 120 fps)

    /// Frames a second the after-set analysis uses, or nil for every frame.
    static func analysisMaxRate(_ d: UserDefaults = .standard) -> Double? {
        d.bool(forKey: analyzeEveryFrame) ? nil : 120
    }

    static func analysisSettings(_ d: UserDefaults = .standard) -> AnalysisSettings {
        let cutoff = d.object(forKey: cutoffHz) as? Double ?? 8.0
        let plateCm = d.object(forKey: plateDiameterCm) as? Double ?? 45.0
        let tilt = d.object(forKey: tiltCorrection) as? Bool ?? true
        return AnalysisSettings(plateDiameterM: plateCm / 100, cutoffHz: cutoff, tiltCorrection: tilt)
    }
}

/// Targets a program session sets for one set, kept apart from the lift's saved targets.
struct SessionTargets {
    var exerciseID: String
    var lossCutoffPct: Double?
    var zone: ClosedRange<Double>?
    var restLowMin: Double?
    var restHighMin: Double?
}

/// Rest between sets: when it started and how long the plan calls for.
struct RestTimerState: Equatable {
    var start: Date
    var lowSec: Double      // rest is "done" here
    var highSec: Double
    var extraSec: Double = 0

    func elapsed(_ now: Date) -> Double { now.timeIntervalSince(start) }
    var doneAt: Double { lowSec + extraSec }
}
