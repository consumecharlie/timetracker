import SwiftUI
import TimeTrackerCore

@main
struct TimeTrackerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            // SF Symbols: drawn for menu bar size and tinted by macOS for light and dark menu bars.
            Image(systemName: model.isPaused ? "pause.circle.fill" : "clock.fill")
            if !model.reviewItems.isEmpty {
                Text("\(model.reviewItems.count)")  // entries waiting for a look
            }
        }
        .menuBarExtraStyle(.window)

        Window("TimeTracker Settings", id: "settings") {
            SettingsView().environmentObject(model)
        }
        .defaultSize(width: 1100, height: 780)
        .windowResizability(.contentMinSize)
    }
}
