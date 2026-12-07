import SwiftUI
import TimeTrackerCore

@main
struct TimeTrackerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
                .onAppear { appDelegate.model = model }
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

/// Opening TimeTracker again (Dock icon, Finder, Spotlight) shows the main window, so the app is
/// reachable even when its menu bar icon isn't.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var fallbackWindow: NSWindow?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func showMainWindow() {
        if let open = QA.openMain {
            open()
        } else if let model = model ?? AppModel.shared {
            // The menu bar icon never appeared, so SwiftUI can't open the window for us: host it directly.
            if fallbackWindow == nil {
                let window = NSWindow(contentViewController: NSHostingController(rootView: MainView().environmentObject(model)))
                window.title = "TimeTracker"
                window.setContentSize(NSSize(width: 1180, height: 760))
                window.isReleasedWhenClosed = false
                fallbackWindow = window
            }
            fallbackWindow?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
