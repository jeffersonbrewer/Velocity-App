import SwiftUI

@main
struct VelocityApp: App {
    @State private var coach = Coach()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(coach)
                .environment(coach.model)
                // A new athlete means a new model: rebuild the screens so none keeps the last athlete's state.
                .id(coach.activeID)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { _, p in
            if p == .background { coach.autoBackup() }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Coach.self) private var coach

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            TodayView()
                .tabItem { Label("Today", systemImage: "waveform.path.ecg") }
                .tag(AppTab.today)
            HistoryView()
                .tabItem { Label("History", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.history)
            ProgramView()
                .tabItem { Label("Program", systemImage: "list.bullet.clipboard") }
                .tag(AppTab.program)
            AthletesView()
                .tabItem { Label("Athletes", systemImage: "person.2") }
                .tag(AppTab.athletes)
            SettingsView(showsDone: false)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if coach.isCoaching && model.selectedTab != .athletes { AthleteBanner() }
        }
    }
}
