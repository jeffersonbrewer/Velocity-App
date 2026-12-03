import SwiftUI
import VelocityCore

/// Build or edit a block: length, and for each day the main lift, its goal and accessories.
struct BlockBuilderView: View {
    let existing: Program?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.unit) private var unitRaw = WeightUnit.lb.rawValue
    @State private var program = Program(days: [])
    @State private var choosingDrop = false
    @State private var dropping: ProgramDay?

    private var unit: WeightUnit { WeightUnit(rawValue: unitRaw) ?? .lb }
    private let programmable = ExerciseCatalog.all

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $program.weeks, in: 3...10) {
                        HStack { Text("Weeks"); Spacer(); Text("\(program.weeks)").monospacedDigit() }
                    }
                    Stepper(value: Binding(get: { program.days.count }, set: { n in
                        if existing != nil && n < program.days.count { choosingDrop = true } else { resizeDays(n) }
                    }), in: 1...4) {
                        HStack { Text("Sessions per week"); Spacer(); Text("\(program.days.count)").monospacedDigit() }
                    }
                } header: { Text("Block") } footer: {
                    if existing != nil {
                        Text("You stay in week \(program.progress.week). A day you add starts this week; when you drop a day you can move its lift onto another day. The last week is always a deload.")
                    } else {
                        Text("The last week is always a deload, followed by a profile test. Each day can have its own goal.")
                    }
                }

                balanceSection

                ForEach($program.days) { $day in
                    Section {
                        TextField("Name", text: $day.name)
                        liftRows(title: day.extras.isEmpty ? "Main lift" : "Main lift 1", exerciseID: $day.mainExerciseID, goal: $day.goal)
                        ForEach(Array(day.extras.indices), id: \.self) { i in
                            liftRows(title: "Main lift \(i + 2)", exerciseID: $day.extras[i].exerciseID, goal: $day.extras[i].goal)
                            Button("Remove main lift \(i + 2)", role: .destructive) { day.extras.remove(at: i) }
                                .font(.subheadline)
                        }
                        if day.extras.count < 2 {
                            Button {
                                let next = programmable.first { e in !day.lifts.contains { $0.exerciseID == e.id } } ?? programmable[0]
                                day.extras.append(MainLift(exerciseID: next.id, goal: day.goal == .power ? .maxStrength : .power))
                            } label: {
                                Label(day.extras.isEmpty ? "Add a second main lift" : "Add another main lift", systemImage: "plus.circle")
                            }
                            .font(.subheadline)
                        }
                        ForEach($day.accessories) { $a in
                            AccessoryEditor(accessory: $a, goal: day.goal, unit: unit)
                        }
                        .onDelete { day.accessories.remove(atOffsets: $0) }
                        AccessoryPicker(title: "Add accessory", fullWidth: true) { e in
                            day.accessories.append(AccessoryLibrary.plan(e, goal: day.goal, unit: unit))
                        }
                        Button("Suggest accessories") {
                            day.accessories = AccessoryLibrary.fill(day, in: program.days, unit: unit)
                        }
                        .font(.subheadline)
                        if existing != nil && program.days.count > 1 {
                            Button("Drop this day", role: .destructive) { dropping = day }
                                .font(.subheadline)
                        }
                    } header: { Text(day.name.isEmpty ? "Day" : day.name) } footer: {
                        Text("Suggestions put one accessory on the main lift's pattern and fill the rest from the patterns your week covers least, including combos. Each set logs reps and RIR; the next load is set from them. Leave a start load at 0 to find it in the first session.")
                    }
                }
            }
            .confirmationDialog("Which day do you want to drop?", isPresented: $choosingDrop, titleVisibility: .visible) {
                ForEach(program.days) { d in Button("\(d.name): \(d.liftNames)") { dropping = d } }
            }
            .confirmationDialog("Drop \(dropping?.name ?? "this day")?", isPresented: Binding(get: { dropping != nil }, set: { if !$0 { dropping = nil } }),
                                titleVisibility: .visible, presenting: dropping) { d in
                ForEach(program.days.filter { $0.id != d.id && $0.extras.count < 2 }) { other in
                    Button("Move \(d.liftNames) to \(other.name) as a second lift") { drop(d, moveTo: other.id) }
                }
                Button("Just drop the day", role: .destructive) { drop(d, moveTo: nil) }
            } message: { d in
                Text("\(d.name) has \(d.liftNames). You can keep training it by adding it to another day, after that day's main lift.")
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneButton()
            .navigationTitle(existing == nil ? "New block" : "Edit block")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Start" : "Save") {
                        var p = program
                        for i in p.days.indices { p.days[i].accessories.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty } }
                        model.program = p
                        dismiss()
                    }
                    .disabled(program.days.isEmpty)
                }
            }
            .onAppear {
                if let existing { program = existing }
                else {
                    let start = programmable.contains { $0.id == model.currentExerciseID } ? model.currentExerciseID : programmable[0].id
                    program = .starter(goal: .maxStrength, exerciseID: start, daysPerWeek: 2, unit: unit)
                }
            }
        }
    }

    private var balanceSection: some View {
        let days = AccessoryLibrary.balance(program.days)
        let counts = PatternBalance.counts(days)
        let flags = PatternBalance.flags(days)
        return Section {
            ForEach(["Squat / lunge", "Hinge", "Push", "Pull", "Core / carry", "Arms", "Jump / throw"], id: \.self) { f in
                let n = counts[f] ?? 0
                if n > 0 || !["Arms", "Jump / throw"].contains(f) {
                    HStack { Text(f); Spacer(); Text("\(n)×").monospacedDigit().foregroundStyle(n == 0 ? Theme.warn : Theme.muted) }
                        .font(.subheadline)
                }
            }
            ForEach(flags, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn) }
        } header: { Text("Movement patterns this week") } footer: {
            Text("Main lifts and accessories together. A combo counts toward each pattern it trains.")
        }
    }

    /// A main lift's pickers, its goal's numbers, and its 1RM.
    @ViewBuilder
    private func liftRows(title: String, exerciseID: Binding<String>, goal: Binding<TrainingGoal>) -> some View {
        Picker(title, selection: exerciseID) {
            ForEach(programmable) { Text($0.name).tag($0.id) }
        }
        Picker("Goal", selection: goal) {
            ForEach(TrainingGoal.allCases) { Text($0.rawValue).tag($0) }
        }
        let t = GoalTemplate.forLift(goal.wrappedValue, exerciseID: exerciseID.wrappedValue)
        Text("\(Int(t.pctLow * 100))–\(Int(t.pctHigh * 100))% 1RM · stop at \(Int(t.lossLow))–\(Int(t.lossHigh))% loss · \(t.setsLow)–\(t.setsHigh) sets of up to \(t.repCapPerSet)")
            .font(.caption).foregroundStyle(Theme.muted)
        KnownOneRmField(exerciseID: exerciseID.wrappedValue, unit: unit)
            .id(exerciseID.wrappedValue)
        if let why = model.programBlocker(exerciseID.wrappedValue) {
            Text(why).font(.caption).foregroundStyle(Theme.warn)
        } else if let orm = model.programOneRm(exerciseID.wrappedValue) {
            Text(orm.fromProfile ? "Using your profile's estimated 1RM (\(unit.format(kg: unit.roundedToStep(kg: orm.kg))) \(unit.rawValue)). An entered 1RM is used instead once it's newer than your last profile test."
                                 : "Using the 1RM you entered. A new profile test replaces it.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
    }

    /// Remove a day mid-block, keeping the lifter's place, and optionally move its lifts onto another day.
    private func drop(_ d: ProgramDay, moveTo target: UUID?) {
        guard let i = program.days.firstIndex(where: { $0.id == d.id }) else { return }
        if let target, let t = program.days.firstIndex(where: { $0.id == target }) {
            for lift in d.lifts where program.days[t].extras.count < 2 && !program.days[t].lifts.contains(where: { $0.exerciseID == lift.exerciseID }) {
                program.days[t].extras.append(MainLift(exerciseID: lift.exerciseID, goal: lift.goal))
            }
        }
        program.days.remove(at: i)
        program.progress.removeDay(at: i, newDaysPerWeek: program.days.count, weeks: program.weeks)
        dropping = nil
    }

    private func resizeDays(_ n: Int) {
        let names = ["Day A", "Day B", "Day C", "Day D", "Day E"]
        while program.days.count < n {
            let last = program.days.last
            let ex = last?.mainExerciseID ?? programmable[0].id, goal = last?.goal ?? .maxStrength
            let name = names.first { nm in !program.days.contains { $0.name == nm } } ?? "Day \(program.days.count + 1)"
            var day = ProgramDay(name: name, mainExerciseID: ex, goal: goal)
            day.accessories = AccessoryLibrary.fill(day, in: program.days + [day], unit: unit)
            program.days.append(day)
        }
        while program.days.count > n { program.days.removeLast() }
        program.progress.day = min(program.progress.day, max(0, n - 1))
    }
}

struct AccessoryEditor: View {
    @Binding var accessory: AccessoryPlan
    let goal: TrainingGoal
    let unit: WeightUnit

    var body: some View {
        let e = accessory.exercise
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if e == nil {
                    TextField("Exercise", text: $accessory.name).fontWeight(.semibold)
                } else {
                    Text(accessory.name).fontWeight(.semibold)
                }
                Spacer()
                AccessoryPicker(title: "Change") { picked in
                    var next = AccessoryLibrary.plan(picked, goal: goal, unit: unit)
                    next.id = accessory.id
                    next.sets = accessory.sets
                    accessory = next
                }
                .font(.caption)
            }
            if let e {
                Text(e.patterns.map(\.rawValue).joined(separator: " · ") + (e.isCombo ? " · combo" : ""))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            Stepper("\(accessory.sets) sets", value: $accessory.sets, in: 1...6)
            HStack {
                Stepper("\(accessory.repLow)–\(accessory.repHigh) reps", value: $accessory.repLow, in: 1...max(1, accessory.repHigh))
                Stepper("Top of rep range", value: $accessory.repHigh, in: accessory.repLow...30).labelsHidden()
            }
            Stepper("Stop at \(accessory.rir) RIR", value: Binding(get: { accessory.rir }, set: { accessory.targetRIR = $0 }), in: 0...5)
            // Every accessory can take a load; for bodyweight moves it's added load (vest, belt, plate).
            LoadField(loadKg: $accessory.loadKg, unit: unit, label: loadLabel(e, start: true))
            if e?.takesLoad == false {
                Text("Bodyweight: leave at 0, or enter added load (vest, belt or plate). With 0, add load once every set reaches the top of the range.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .font(.subheadline)
    }
}

/// Library menu grouped by movement pattern, with combos and a typed option.
struct AccessoryPicker: View {
    let title: String
    var fullWidth = false
    let onPick: (AccessoryExercise?) -> Void

    var body: some View {
        Menu {
            Menu("Combos") {
                ForEach(AccessoryLibraryData.all.filter(\.isCombo)) { e in Button(e.name) { onPick(e) } }
            }
            ForEach(MovementPattern.allCases) { p in
                let list = AccessoryLibraryData.all.filter { !$0.isCombo && $0.patterns.first == p }
                if !list.isEmpty {
                    Menu(p.rawValue) {
                        ForEach(list) { e in Button(e.name) { onPick(e) } }
                    }
                }
            }
            Button("Other (type a name)") { onPick(nil) }
        } label: {
            if fullWidth {
                Label(title, systemImage: "plus.circle").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            } else {
                Text(title)
            }
        }
    }
}

/// Enter a 1RM tested outside the app, so a lift can be programmed before its first profile test.
/// With `explicitSave` (the Profile screen) the value is kept only when Save is tapped, and a
/// short "Known 1RM updated" note confirms it; otherwise it saves as you type.
struct KnownOneRmField: View {
    let exerciseID: String
    let unit: WeightUnit
    var explicitSave = false
    @Environment(AppModel.self) private var model
    @State private var draftKg: Double?
    @State private var justSaved = false

    var body: some View {
        let p = model.prefs(for: exerciseID)
        let stored = p.knownOneRmKg ?? 0
        VStack(alignment: .leading, spacing: 6) {
            if explicitSave {
                LoadField(loadKg: Binding(get: { draftKg ?? stored }, set: { draftKg = $0; justSaved = false }),
                          unit: unit, label: "Known 1RM")
                let changed = abs((draftKg ?? stored) - stored) > 0.001
                HStack {
                    if justSaved {
                        Label("Known 1RM updated", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.good)
                            .transition(.opacity)
                    } else if let kg = p.knownOneRmKg, let d = p.knownOneRmDate {
                        Text("Saved: \(unit.format(kg: kg)) \(unit.rawValue), \(d.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if changed {
                        Button("Cancel") { draftKg = nil }.font(.subheadline)
                    }
                    Button("Save") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        model.setKnownOneRm(exerciseID, kg: draftKg ?? stored)
                        draftKg = nil
                        withAnimation { justSaved = true }
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        Task { try? await Task.sleep(for: .seconds(4)); withAnimation { justSaved = false } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!changed)
                }
            } else {
                LoadField(loadKg: Binding(get: { stored }, set: { model.setKnownOneRm(exerciseID, kg: $0) }),
                          unit: unit, label: "Known 1RM")
                if let kg = p.knownOneRmKg, let d = p.knownOneRmDate {
                    Label("Saved: \(unit.format(kg: kg)) \(unit.rawValue), \(d.formatted(.dateTime.month(.abbreviated).day()))",
                          systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(Theme.good)
                } else {
                    Text("Type it and tap Done: it saves on its own.").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
        .onChange(of: exerciseID) { _, _ in draftKg = nil; justSaved = false }
    }
}

/// The load field's label for an accessory: per hand for dumbbells, added load for bodyweight moves.
func loadLabel(_ e: AccessoryExercise?, start: Bool = false) -> String {
    let base: String
    switch e?.equipment {
    case .dumbbell?: base = "Load (each)"
    case .bodyweight?: base = "Added load"
    default: base = "Load"
    }
    return start ? "Start " + base.prefix(1).lowercased() + base.dropFirst() : base
}
