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
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("TimeTracker", id: "main") {
            MainView().environmentObject(model)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.timer == nil ? "Start Timer" : "Stop Timer") {
                    Task { if model.timer == nil { await model.startTimer() } else { await model.stopTimer() } }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
