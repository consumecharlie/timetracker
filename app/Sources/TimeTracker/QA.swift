import AppKit
import SwiftUI
import TimeTrackerCore

/// Local-only hooks for checking the interface without clicking through it by hand:
///   com.consumemedia.timetracker.qa.show      object = page (today, review, testDay, rules, settings)
///   com.consumemedia.timetracker.qa.snapshot  object = file name; saves PNGs of TimeTracker's own
///                                             windows to ~/Library/Application Support/TimeTracker/qa/
/// The app draws its own windows itself, so no screen-recording permission is involved.
@MainActor
enum QA {
    static var openMain: (() -> Void)?
    static var openSettings: (() -> Void)?

    static func install(_ model: AppModel) {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.show"), object: nil, queue: .main) { note in
            let page = note.object as? String ?? "today"
            Task { @MainActor in
                if page == "settings" { openSettings?(); return }
                if let s = AppSection(rawValue: page) { model.section = s }
                model.showInspector = true
                openMain?()
                NSApp.activate(ignoringOtherApps: true)
                // Select the first row so the inspector has something to show.
                switch model.section {
                case .today: model.todaySelected = model.todayEntries.first?.id
                case .review: model.reviewSelected = model.reviewItems.first?.id
                case .testDay: model.testSelected = testRows(model.testResult).first?.id
                case .rules: break
                }
            }
        }
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.snapshot"), object: nil, queue: .main) { note in
            let name = (note.object as? String ?? "snapshot").replacingOccurrences(of: "/", with: "-")
            Task { @MainActor in snapshot(name: name) }
        }
    }

    static func snapshot(name: String) {
        let dir = Paths.localDir.appendingPathComponent("qa", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, window) in NSApp.windows.enumerated() where window.isVisible && window.frame.width > 200 {
            // The frame view includes the title bar and toolbar, not just the content.
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let title = window.title.isEmpty ? "window\(i)" : window.title.replacingOccurrences(of: " ", with: "_")
            try? rep.representation(using: .png, properties: [:])?
                .write(to: dir.appendingPathComponent("\(name)-\(title).png"))
        }
    }
}

/// The menu bar label. It's always on screen, so it's where the window-opening actions are picked up.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: model.isPaused ? "pause.circle.fill" : "clock.fill")
            .onAppear {
                QA.openMain = { openWindow(id: "main") }
                QA.openSettings = { openSettings(); NSApp.activate(ignoringOtherApps: true) }
                QA.install(model)
            }
        if !model.reviewItems.isEmpty {
            Text("\(model.reviewItems.count)")  // entries waiting for a look
        }
    }
}
