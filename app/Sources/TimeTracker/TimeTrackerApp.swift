import SwiftUI
import TimeTrackerCore

@main
struct TimeTrackerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(systemName: model.isPaused ? "pause.circle" : (model.reviewItems.isEmpty ? "clock" : "clock.badge.exclamationmark"))
        }
        .menuBarExtraStyle(.window)

        Window("TimeTracker Settings", id: "settings") {
            SettingsView().environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}
