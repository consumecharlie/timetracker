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

        Window("TimeTracker", id: "main") {
            MainView().environmentObject(model)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Sync Now") { Task { await model.runMatcher() } }
                    .keyboardShortcut("r")
                    .disabled(!model.config.postsToClickUp || model.running)
            }
        }

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
