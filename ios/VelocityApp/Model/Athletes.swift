import Foundation
import Observation
import VelocityCore

/// Someone trained with this phone: the owner, or a client the owner coaches.
/// The id is permanent so an athlete's data can later sync with their own phone.
struct Athlete: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var notes: String = ""
    var created = Date()
    /// The phone's owner. Their data stays where it was before athletes existed.
    var isOwner = false
}

/// Where each athlete's data lives: the owner's at the top of Application Support (as before 0.22),
/// each client's in Athletes/<id>/ with the same layout (Sets/, program.json, debriefs.json,
/// manual-sets.json, athlete.json), so a client's folder is complete on its own.
enum AthleteFolders {
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    static var clients: URL { support.appendingPathComponent("Athletes", isDirectory: true) }

    static func folder(for a: Athlete) -> URL {
        a.isOwner ? support : clients.appendingPathComponent(a.id.uuidString, isDirectory: true)
    }
}

/// Per-athlete values kept in the athlete's folder: body mass, last exercise and each exercise's settings.
struct AthleteSettings: Codable, Hashable {
    var bodyMassKg: Double?
    var lastExercise: String?
    var prefs: [String: ExercisePrefs]?
}

enum AthleteSettingsFile {
    static func url(_ root: URL) -> URL { root.appendingPathComponent("athlete.json") }

    static func load(_ root: URL) -> AthleteSettings {
        guard let data = try? Data(contentsOf: url(root)),
              let s = try? JSONDecoder().decode(AthleteSettings.self, from: data) else { return AthleteSettings() }
        return s
    }

    static func save(_ s: AthleteSettings, _ root: URL) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: url(root), options: .atomic)
    }

    static func update(_ root: URL, _ change: (inout AthleteSettings) -> Void) {
        var s = load(root)
        change(&s)
        save(s, root)
    }
}

/// The athlete list, in Application Support/athletes.json.
enum AthleteStore {
    static var url: URL { AthleteFolders.support.appendingPathComponent("athletes.json") }
    static let activeKey = "activeAthleteID"

    /// The saved list, always with the owner first.
    static func load() -> [Athlete] {
        var list = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Athlete].self, from: $0) } ?? []
        if !list.contains(where: \.isOwner) { list.insert(Athlete(name: "Me", isOwner: true), at: 0) }
        return list
    }

    static func save(_ list: [Athlete]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? FileManager.default.createDirectory(at: AthleteFolders.support, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// One athlete's whole record, read from or written to their folder (backups and the coach's list).
struct AthleteData: Codable {
    var athlete: Athlete
    var sets: [SetRecord]
    var program: Program?
    var debriefs: [SessionDebrief]
    var manualSets: [ManualSet]
    var settings: AthleteSettings

    static func load(_ a: Athlete) -> AthleteData {
        let root = AthleteFolders.folder(for: a)
        return AthleteData(athlete: a,
                           sets: SetStore(folder: root.appendingPathComponent("Sets", isDirectory: true)).loadAll(),
                           program: ProgramStore.load(root), debriefs: DebriefStore.load(root),
                           manualSets: ManualSetStore.load(root), settings: AthleteSettingsFile.load(root))
    }

    /// Replace what's in the athlete's folder with this record.
    func write() throws {
        let root = AthleteFolders.folder(for: athlete)
        let store = SetStore(folder: root.appendingPathComponent("Sets", isDirectory: true))
        for old in store.loadAll() { store.delete(old.id) }
        for r in sets { try store.save(r) }
        ProgramStore.save(program, root)
        DebriefStore.save(debriefs, root)
        ManualSetStore.save(manualSets, root)
        AthleteSettingsFile.save(settings, root)
    }
}

/// A coach's glance at one athlete.
struct AthleteSummary {
    var setCount = 0
    var lastTrained: Date?
    /// Training days in the last 28 days.
    var recentDays = 0
    var programLine: String?
    var lastReading: Readiness?
    /// Main lifts with a 1RM: from the profile test, else a typed known 1RM.
    var oneRms: [(name: String, kg: Double, typed: Bool)] = []

    static func build(_ d: AthleteData, now: Date = Date()) -> AthleteSummary {
        var s = AthleteSummary()
        let sets = d.sets.compactMap(AnalyzedSet.init(record:))
        let dates = sets.map(\.date) + d.manualSets.map(\.date)
        s.setCount = dates.count
        s.lastTrained = dates.max()
        let cal = Calendar.current
        let since = cal.date(byAdding: .day, value: -28, to: now) ?? now
        s.recentDays = Set(dates.filter { $0 >= since }.map { cal.startOfDay(for: $0) }).count
        if let p = d.program, !p.days.isEmpty {
            s.programLine = p.progress.finished ? "Block finished" : "Program: week \(min(p.progress.week, p.weeks)) of \(p.weeks)"
            s.lastReading = p.log.last(where: { $0.skipped != true })?.reading
        }
        // Main lifts: the program's, then anything with profile tests or a typed 1RM.
        var ids: [String] = []
        for day in d.program?.days ?? [] { for l in day.lifts where !ids.contains(l.exerciseID) { ids.append(l.exerciseID) } }
        for set in sets where set.setType != .working && !ids.contains(set.exerciseID) { ids.append(set.exerciseID) }
        for (id, p) in d.settings.prefs ?? [:] where p.knownOneRmKg != nil && !ids.contains(id) { ids.append(id) }
        for id in ids {
            let prefs = d.settings.prefs?[id]
            let name = ExerciseCatalog.exercise(id: id)?.name ?? id
            if let kg = AppModel.profile(for: id, sets: sets, editedMvt: prefs?.editedMvt).oneRmKg {
                s.oneRms.append((name, kg, false))
            } else if let kg = prefs?.knownOneRmKg {
                s.oneRms.append((name, kg, true))
            }
        }
        return s
    }
}

/// The athletes on this phone and which one is being trained. Switching builds a fresh model
/// on the new athlete's folder, so every screen shows that athlete's sets, profiles and program.
@Observable
final class Coach {
    private(set) var athletes: [Athlete]
    private(set) var activeID: UUID
    private(set) var model: AppModel

    init() {
        let list = AthleteStore.load()
        AthleteStore.save(list)
        let saved = UserDefaults.standard.string(forKey: AthleteStore.activeKey).flatMap(UUID.init(uuidString:))
        let active = list.first { $0.id == saved } ?? list[0]
        athletes = list
        activeID = active.id
        model = AppModel(root: AthleteFolders.folder(for: active))
        model.coach = self
        model.clientName = active.isOwner ? nil : active.name
    }

    var active: Athlete { athletes.first { $0.id == activeID } ?? athletes[0] }
    var owner: Athlete { athletes.first(where: \.isOwner) ?? athletes[0] }
    var clients: [Athlete] { athletes.filter { !$0.isOwner } }
    /// More than one athlete: screens show whose data they are.
    var isCoaching: Bool { athletes.count > 1 }

    // MARK: Switching

    /// Train another athlete. Body mass is the one per-athlete value the screens read from
    /// UserDefaults, so it's swapped; everything else is read from the athlete's folder.
    @MainActor
    func switchTo(_ id: UUID) {
        guard id != activeID, let next = athletes.first(where: { $0.id == id }) else { return }
        let d = UserDefaults.standard
        let outgoing = AthleteFolders.folder(for: active)
        let bm = d.double(forKey: SettingsKey.bodyMassKg)
        AthleteSettingsFile.update(outgoing) { $0.bodyMassKg = bm > 0 ? bm : nil }
        model.rest = nil
        model.sessionTargets = nil

        let incoming = AthleteFolders.folder(for: next)
        d.set(AthleteSettingsFile.load(incoming).bodyMassKg ?? 0, forKey: SettingsKey.bodyMassKg)
        activeID = id
        d.set(id.uuidString, forKey: AthleteStore.activeKey)
        let tab = model.selectedTab
        model = AppModel(root: incoming)
        model.coach = self
        model.clientName = next.isOwner ? nil : next.name
        model.selectedTab = tab
    }

    // MARK: Editing the list

    @discardableResult
    func add(name: String, bodyMassKg: Double?, notes: String) -> Athlete {
        let a = Athlete(name: name.trimmingCharacters(in: .whitespaces), notes: notes)
        AthleteSettingsFile.save(AthleteSettings(bodyMassKg: bodyMassKg), AthleteFolders.folder(for: a))
        athletes.append(a)
        AthleteStore.save(athletes)
        return a
    }

    func update(_ a: Athlete) {
        guard let i = athletes.firstIndex(where: { $0.id == a.id }) else { return }
        athletes[i] = a
        AthleteStore.save(athletes)
        if a.id == activeID, !a.isOwner { model.clientName = a.name }
    }

    /// Body mass of any athlete (the active one's is in Settings).
    func bodyMassKg(of a: Athlete) -> Double? {
        if a.id == activeID {
            let v = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
            return v > 0 ? v : nil
        }
        return AthleteSettingsFile.load(AthleteFolders.folder(for: a)).bodyMassKg
    }

    func setBodyMass(_ kg: Double?, of a: Athlete) {
        if a.id == activeID { UserDefaults.standard.set(kg ?? 0, forKey: SettingsKey.bodyMassKg) }
        else { AthleteSettingsFile.update(AthleteFolders.folder(for: a)) { $0.bodyMassKg = kg } }
    }

    /// Delete a client and all their data. The owner can't be deleted; a client being trained
    /// is switched away from first. A backup is taken before anything is removed.
    @MainActor
    func delete(_ id: UUID) async {
        guard let a = athletes.first(where: { $0.id == id }), !a.isOwner else { return }
        _ = try? await backUp()
        if activeID == id { switchTo(owner.id) }
        athletes.removeAll { $0.id == id }
        AthleteStore.save(athletes)
        try? FileManager.default.removeItem(at: AthleteFolders.folder(for: a))
    }

    // MARK: Backups (every athlete in one file)

    /// The active athlete from memory, so the backup matches the screen.
    @MainActor
    private func activeData() -> AthleteData {
        let bm = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
        return AthleteData(athlete: active, sets: model.sets.map(\.record), program: model.program,
                           debriefs: model.debriefs, manualSets: model.manualSets,
                           settings: AthleteSettings(bodyMassKg: bm > 0 ? bm : nil, lastExercise: model.currentExerciseID,
                                                     prefs: model.prefs))
    }

    @MainActor
    @discardableResult
    func backUp() async throws -> URL {
        let activeNow = activeData()
        let others = athletes.filter { $0.id != activeID }
        let list = athletes
        let current = BackupSettings.current()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return try await Task.detached(priority: .utility) {
            let all = [activeNow] + others.map(AthleteData.load)
            let me = all.first { $0.athlete.isOwner } ?? activeNow
            var settings = current
            // The top level stays the owner's data, readable by versions before 0.22.
            settings.doubles[SettingsKey.bodyMassKg] = me.settings.bodyMassKg ?? 0
            if let ex = me.settings.lastExercise { settings.strings[SettingsKey.lastExercise] = ex }
            let file = BackupFile(created: Date(), appVersion: version, sets: me.sets, program: me.program,
                                  debriefs: me.debriefs, manualSets: me.manualSets, prefs: me.settings.prefs ?? [:],
                                  settings: settings, athletes: list,
                                  clients: all.filter { !$0.athlete.isOwner })
            let data = try BackupStore.encoder.encode(file)
            return try BackupStore.write(data, date: file.created)
        }.value
    }

    /// Back up when there's data and the last backup is older than `minInterval`.
    @MainActor
    func autoBackup(minInterval: TimeInterval = 15 * 60) {
        guard model.loaded else { return }
        let m = model
        guard isCoaching || !(m.sets.isEmpty && m.program == nil && m.debriefs.isEmpty) else { return }
        let last = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: BackupStore.lastBackupKey))
        guard Date().timeIntervalSince(last) >= minInterval else { return }
        Task { try? await backUp() }
    }

    /// Replace the data on this phone with a backup, after backing up what's here. A backup from
    /// before 0.22 holds only the owner's data, so clients on the phone are kept. Ends on the owner.
    @MainActor
    func restore(_ b: BackupFile) async throws {
        if !active.isOwner {
            let bm = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
            AthleteSettingsFile.update(AthleteFolders.folder(for: active)) { $0.bodyMassKg = bm > 0 ? bm : nil }
        }
        try await backUp()
        var ownerRecord = owner
        if let saved = b.athletes?.first(where: \.isOwner) { ownerRecord.name = saved.name; ownerRecord.notes = saved.notes }
        let me = AthleteData(athlete: ownerRecord, sets: b.sets, program: b.program, debriefs: b.debriefs,
                             manualSets: b.manualSets,
                             settings: AthleteSettings(bodyMassKg: b.settings.doubles[SettingsKey.bodyMassKg].flatMap { $0 > 0 ? $0 : nil },
                                                       lastExercise: b.settings.strings[SettingsKey.lastExercise],
                                                       prefs: b.prefs))
        let clients = b.clients
        try await Task.detached(priority: .userInitiated) {
            try me.write()
            if let clients {
                try? FileManager.default.removeItem(at: AthleteFolders.clients)
                for c in clients { try c.write() }
            }
        }.value
        b.settings.apply()
        if let clients { athletes = [ownerRecord] + clients.map(\.athlete) }
        else if let i = athletes.firstIndex(where: \.isOwner) { athletes[i] = ownerRecord }
        AthleteStore.save(athletes)
        activeID = ownerRecord.id
        UserDefaults.standard.set(activeID.uuidString, forKey: AthleteStore.activeKey)
        let tab = model.selectedTab
        model = AppModel(root: AthleteFolders.support)
        model.coach = self
        model.selectedTab = tab
    }
}
