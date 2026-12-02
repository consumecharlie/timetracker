import SwiftUI
import TimeTrackerCore

@main
struct TimeTrackerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(nsImage: MenuBarIcon.image(paused: model.isPaused, needsReview: !model.reviewItems.isEmpty))
        }
        .menuBarExtraStyle(.window)

        Window("TimeTracker Settings", id: "settings") {
            SettingsView().environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}
