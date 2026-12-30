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

    private static var installed = false

    static func install(_ model: AppModel) {
        guard !installed else { return }
        installed = true
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.show"), object: nil, queue: .main) { note in
            let page = note.object as? String ?? "today"
            Task { @MainActor in
                if page == "settings" { openSettings?(); return }
                if let s = AppSection(rawValue: page) { model.section = s }
                model.showInspector = true
                (NSApp.delegate as? AppDelegate)?.showMainWindow()
                NSApp.activate(ignoringOtherApps: true)
                // Select the first row so the inspector has something to show.
                switch model.section {
                case .today: model.todaySelected = model.todayEntries.first?.id
                case .review: model.reviewSelected = model.reviewItems.first?.id
                case .testDay: model.testSelected = testRows(model.testResult).first?.id
                case .conversations: model.conversationSelected = model.conversationRows.first?.id
                case .rules: break
                }
            }
        }
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.dump"), object: nil, queue: .main) { _ in
            Task { @MainActor in dumpViews() }
        }
        // Run Test a Day on a day ("today" or yyyy-MM-dd) and write the result to qa/test.json.
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.test"), object: nil, queue: .main) { note in
            let arg = note.object as? String ?? "today"
            Task { @MainActor in
                guard let model = AppModel.shared else { return }
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
                model.testDate = arg == "today" ? Date() : (f.date(from: arg) ?? Date())
                model.section = .testDay
                await model.runTest()
                struct Out: Codable { var error: String?; var agree: Double?; var total: Double?; var rows: [EntryRow] }
                let r = model.testResult
                let out = Out(error: model.testError, agree: r?.accuracy?.agree, total: r?.accuracy?.total,
                              rows: ((r?.posted ?? []) + (r?.review ?? [])).sorted { $0.start < $1.start })
                let dir = Paths.localDir.appendingPathComponent("qa")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? Files.writeJSON(out, to: dir.appendingPathComponent("test.json"))
            }
        }
        center.addObserver(forName: .init("com.consumemedia.timetracker.qa.snapshot"), object: nil, queue: .main) { note in
            let name = (note.object as? String ?? "snapshot").replacingOccurrences(of: "/", with: "-")
            Task { @MainActor in snapshot(name: name) }
        }
    }

    /// Writes the main window's view tree (class, frame in window coordinates, hidden/alpha) to qa/views.txt.
    static func dumpViews() {
        var lines: [String] = []
        // Every window, including the menu bar icon's (NSStatusBarWindow), with where it is on screen.
        for w in NSApp.windows {
            lines.append("ALL \(type(of: w)) title=\"\(w.title)\" visible=\(w.isVisible) onScreen=\(w.isOnActiveSpace) frame=\(w.frame) level=\(w.level.rawValue)")
        }
        lines.append("SCREEN \(NSScreen.main?.frame ?? .zero) menuBarThickness=\(NSStatusBar.system.thickness)")
        func walk(_ v: NSView, _ depth: Int) {
            guard depth < 40 else { return }
            let f = v.convert(v.bounds, to: nil)
            lines.append(String(repeating: " ", count: depth) + "\(type(of: v)) x=\(Int(f.minX)) y=\(Int(f.minY)) w=\(Int(f.width)) h=\(Int(f.height))"
                         + (v.isHidden ? " HIDDEN" : "") + (v.alphaValue < 1 ? " alpha=\(v.alphaValue)" : ""))
            for sub in v.subviews { walk(sub, depth + 1) }
        }
        for window in NSApp.windows where window.isVisible && window.title != "" {
            lines.append("WINDOW \(window.title) \(window.frame)")
            if let root = window.contentView?.superview ?? window.contentView { walk(root, 0) }
        }
        let dir = Paths.localDir.appendingPathComponent("qa", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("views.txt"), atomically: true, encoding: .utf8)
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

            // Second capture straight from the window's layers: picks up layer-drawn content
            // (inspector, lists) that the view-drawing capture above can leave blank.
            if let layer = view.layer {
                let scale = window.backingScaleFactor
                let size = view.bounds.size
                if let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                       bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.scaleBy(x: scale, y: scale)
                    NSColor.windowBackgroundColor.setFill()
                    ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
                    ctx.fill(CGRect(origin: .zero, size: size))
                    layer.render(in: ctx)
                    if let img = ctx.makeImage() {
                        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                            .write(to: dir.appendingPathComponent("\(name)-\(title)-layers.png"))
                    }
                }
            }
        }
    }
}

/// The menu bar label. It's always on screen, so it's where the window-opening actions are picked up.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Like ClickUp's menu bar timer: an icon, and the running time while a timer is on.
        Image(systemName: model.timer != nil ? "stopwatch.fill" : (model.isPaused ? "pause.circle.fill" : "stopwatch"))
            .onAppear {
                QA.openMain = { openWindow(id: "main") }
                QA.openSettings = { openSettings(); NSApp.activate(ignoringOtherApps: true) }
            }
        if model.timer != nil {
            // Plain text the model updates each second: a live .timer Text made the menu bar item disappear.
            Text(model.timerElapsed).monospacedDigit()
        }
    }
}
