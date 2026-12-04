import SwiftUI
import VelocityCore

/// Athletes tab: everyone trained on this phone, a glance at each, and who's being trained now.
/// The whole app (Today, History, Program, profiles, body mass) follows the athlete being trained.
struct AthletesView: View {
    @Environment(Coach.self) private var coach
    @AppStorage(SettingsKey.unit) private var unitRaw = WeightUnit.lb.rawValue
    @State private var summaries: [UUID: AthleteSummary] = [:]
    @State private var adding = false

    private var unit: WeightUnit { WeightUnit(rawValue: unitRaw) ?? .lb }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(coach.athletes) { a in
                        NavigationLink(value: a.id) { row(a) }
                    }
                } footer: {
                    Text("Tap an athlete to see their numbers or train them. While you train someone, every tab shows their sets, profiles, program and body mass, and new sets are saved to them.")
                }
                Section {
                    Button { adding = true } label: { Label("Add athlete", systemImage: "person.badge.plus") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Athletes")
            .navigationDestination(for: UUID.self) { id in
                AthleteDetailView(athleteID: id, summary: summaries[id])
            }
            .sheet(isPresented: $adding) { AddAthleteSheet() }
            .task(id: coach.athletes.map(\.id)) { await loadSummaries() }
        }
    }

    private func row(_ a: Athlete) -> some View {
        HStack(spacing: 12) {
            AthleteInitials(name: a.name, active: a.id == coach.activeID)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(a.name).font(.headline)
                    if a.isOwner { Text("You").font(.caption2).foregroundStyle(Theme.muted) }
                    if a.id == coach.activeID {
                        Text("Training now").font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                }
                Text(summaryLine(a)).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            }
        }
    }

    private func summaryLine(_ a: Athlete) -> String {
        guard let s = summaries[a.id] else { return "…" }
        var parts: [String] = []
        if let d = s.lastTrained {
            parts.append("Last trained \(d.formatted(.relative(presentation: .named)))")
            parts.append("\(s.recentDays) day\(s.recentDays == 1 ? "" : "s") in 4 weeks")
        } else {
            parts.append("No sets yet")
        }
        if let p = s.programLine { parts.append(p) }
        if let r = s.lastReading { parts.append("last readiness \(r.rawValue.lowercased())") }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func loadSummaries() async {
        let activeID = coach.activeID
        let model = coach.model
        // The athlete being trained comes from memory; the rest from their folders, off the main thread.
        let bm = UserDefaults.standard.double(forKey: SettingsKey.bodyMassKg)
        let activeData = AthleteData(athlete: coach.active, sets: model.sets.map(\.record), program: model.program,
                                     debriefs: model.debriefs, manualSets: model.manualSets,
                                     settings: AthleteSettings(bodyMassKg: bm > 0 ? bm : nil, lastExercise: model.currentExerciseID,
                                                               prefs: model.prefs))
        let others = coach.athletes.filter { $0.id != activeID }
        let result = await Task.detached(priority: .userInitiated) {
            var out: [UUID: AthleteSummary] = [activeID: AthleteSummary.build(activeData)]
            for a in others { out[a.id] = AthleteSummary.build(AthleteData.load(a)) }
            return out
        }.value
        summaries = result
    }
}

/// One athlete: their numbers, details, and the button to train them.
struct AthleteDetailView: View {
    let athleteID: UUID
    let summary: AthleteSummary?
    @Environment(Coach.self) private var coach
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.unit) private var unitRaw = WeightUnit.lb.rawValue
    @State private var name = ""
    @State private var notes = ""
    @State private var bodyMassKg = 0.0
    @State private var confirmDelete = false

    private var unit: WeightUnit { WeightUnit(rawValue: unitRaw) ?? .lb }
    private var athlete: Athlete? { coach.athletes.first { $0.id == athleteID } }

    var body: some View {
        Form {
            if let a = athlete {
                Section {
                    if a.id == coach.activeID {
                        Label("You're training \(a.isOwner ? "yourself" : a.name) now", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.good)
                    } else {
                        Button {
                            coach.switchTo(a.id)
                        } label: {
                            Label(a.isOwner ? "Train myself" : "Train \(a.name)", systemImage: "figure.strengthtraining.traditional")
                                .font(.headline)
                        }
                    }
                } footer: {
                    Text("Today, History, Program and Settings › Body mass all switch to this athlete. Their sets, strength profiles, 1RMs and program stay separate from everyone else's.")
                }

                if let s = summary {
                    Section("At a glance") {
                        LabeledContent("Last trained", value: s.lastTrained.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Not yet")
                        LabeledContent("Training days, last 4 weeks", value: "\(s.recentDays)")
                        LabeledContent("Sets logged", value: "\(s.setCount)")
                        if let p = s.programLine { LabeledContent("Program", value: p.replacingOccurrences(of: "Program: ", with: "")) }
                        if let r = s.lastReading { LabeledContent("Last readiness", value: r.rawValue) }
                    }
                    if !s.oneRms.isEmpty {
                        Section {
                            ForEach(s.oneRms, id: \.name) { r in
                                LabeledContent(r.name, value: "\(unit.format(kg: r.kg)) \(unit.rawValue)\(r.typed ? " (typed)" : "")")
                            }
                        } header: { Text("1RM") } footer: {
                            Text("From their profile tests; \"typed\" is a 1RM entered by hand. Train this athlete to see the full profiles in History.")
                        }
                    }
                }

                Section("Details") {
                    TextField("Name", text: $name)
                        .onSubmit { save() }
                    BodyMassField(bodyMassKg: $bodyMassKg, unit: unit)
                    TextField("Notes (injuries, goals, equipment…)", text: $notes, axis: .vertical)
                        .lineLimit(2...6)
                }

                if !a.isOwner {
                    Section {
                        Button("Delete \(a.name)", role: .destructive) { confirmDelete = true }
                    } footer: {
                        Text("Deletes this athlete's sets, profiles and program from the phone. A backup is taken first, so it can be restored from Settings › Backup.")
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneButton()
        .navigationTitle(athlete?.name ?? "Athlete")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard let a = athlete else { return }
            name = a.name; notes = a.notes; bodyMassKg = coach.bodyMassKg(of: a) ?? 0
        }
        .onDisappear { save() }
        .onChange(of: bodyMassKg) { _, v in if let a = athlete { coach.setBodyMass(v > 0 ? v : nil, of: a) } }
        .confirmationDialog("Delete \(athlete?.name ?? "")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete athlete and their data", role: .destructive) {
                Task { await coach.delete(athleteID); dismiss() }
            }
        } message: {
            Text("Their sets, profiles and program are removed from this phone after a backup.")
        }
    }

    private func save() {
        guard var a = athlete else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { a.name = n }
        a.notes = notes
        if a != athlete { coach.update(a) }
    }
}

struct AddAthleteSheet: View {
    @Environment(Coach.self) private var coach
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.unit) private var unitRaw = WeightUnit.lb.rawValue
    @State private var name = ""
    @State private var notes = ""
    @State private var bodyMassKg = 0.0
    @State private var trainNow = true

    private var unit: WeightUnit { WeightUnit(rawValue: unitRaw) ?? .lb }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    BodyMassField(bodyMassKg: $bodyMassKg, unit: unit)
                    TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(2...6)
                } footer: {
                    Text("Body mass is used for total (bar + body) power on squats, deadlifts, pull-ups and dips.")
                }
                Section {
                    Toggle("Train them now", isOn: $trainNow)
                } footer: {
                    Text("They start with no sets. Do a profile test or type a known 1RM on their lifts, then build their program in the Program tab.")
                }
            }
            .keyboardDoneButton()
            .navigationTitle("New athlete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let a = coach.add(name: name, bodyMassKg: bodyMassKg > 0 ? bodyMassKg : nil, notes: notes)
                        dismiss()
                        if trainNow { coach.switchTo(a.id) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// A round badge with the athlete's initials; filled for the athlete being trained.
struct AthleteInitials: View {
    let name: String
    var active = false
    var size: CGFloat = 36

    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        Text(letters.isEmpty ? "?" : letters)
            .font(.system(size: size * 0.4, weight: .semibold))
            .frame(width: size, height: size)
            .background(Circle().fill(active ? Theme.accent : Theme.card))
            .overlay(Circle().stroke(active ? Theme.accent : Theme.line, lineWidth: 1))
            .foregroundStyle(active ? .white : Theme.muted)
    }
}

/// A thin bar above every tab while coaching: who's being trained, and a quick switch.
struct AthleteBanner: View {
    @Environment(Coach.self) private var coach
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(coach.athletes) { a in
                Button {
                    coach.switchTo(a.id)
                } label: {
                    if a.id == coach.activeID { Label(a.name, systemImage: "checkmark") } else { Text(a.name) }
                }
            }
            Divider()
            Button { model.selectedTab = .athletes } label: { Label("All athletes", systemImage: "person.2") }
        } label: {
            HStack(spacing: 8) {
                AthleteInitials(name: coach.active.name, active: true, size: 22)
                Text("Training \(coach.active.isOwner ? "yourself" : coach.active.name)")
                    .font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption2)
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Theme.card)
        }
        .accessibilityIdentifier("athleteBanner")
    }
}
