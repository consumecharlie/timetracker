// Recorder.swift
//
// Runs quietly in the background on each Mac. Every few seconds it notes which
// app is in front, the window title, the browser URL (Chrome-family and Safari)
// and how long since you last touched the keyboard or mouse. It appends that to
// a per-machine, per-day file in iCloud Drive:
//
//   iCloud Drive/TimeTracker/events/<machine>/<YYYY-MM-DD>.jsonl
//
// It only records metadata. No screenshots, no keystrokes, no screen video.
// Each Mac writes only its own folder, so iCloud never has two machines editing
// the same file.
//
// Build:   swiftc -O Recorder.swift -o tt-recorder
// Test:    ./tt-recorder --once        (prints one sample and exits)

import Cocoa
import ApplicationServices

let sampleInterval: TimeInterval = 5
let heartbeatInterval: TimeInterval = 30
// A new line is written whenever idle time crosses one of these thresholds, so
// the matcher knows within a few seconds when you stepped away.
let idleThresholds: [Double] = [30, 120, 300, 600, 1800]

let chromiumBrowsers: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
    "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
    "org.chromium.Chromium", "com.vivaldi.Vivaldi",
]

struct Config {
    var machine: String
    var root: URL
    var once: Bool
}

func loadConfig() -> Config {
    var cfg = Config(
        machine: Host.current().localizedName ?? "mac",
        root: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/TimeTracker"),
        once: false)
    let args = CommandLine.arguments
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--machine" where i + 1 < args.count:
            cfg.machine = args[i + 1]; i += 1
        case "--root" where i + 1 < args.count:
            cfg.root = URL(fileURLWithPath: args[i + 1]); i += 1
        case "--once":
            cfg.once = true
        default:
            break
        }
        i += 1
    }
    cfg.machine = cfg.machine.replacingOccurrences(of: "/", with: "-")
    return cfg
}

final class Recorder {
    let cfg: Config
    let dayFormatter: DateFormatter
    var scripts: [String: NSAppleScript] = [:]
    var lastKey = ""
    var lastBucket = -1
    var lastWrite = Date.distantPast
    var timer: Timer?

    init(cfg: Config) {
        self.cfg = cfg
        dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
    }

    // MARK: signals

    func idleSeconds() -> Double {
        // ~0 = "any input event": keyboard, mouse, trackpad, scroll.
        return CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    func screenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func windowTitle(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let win = window else { return "" }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success
        else { return "" }
        return (title as? String) ?? ""
    }

    func browserURL(bundle: String) -> String {
        let source: String
        if chromiumBrowsers.contains(bundle) {
            source = "tell application id \"\(bundle)\" to return URL of active tab of front window"
        } else if bundle == "com.apple.Safari" {
            source = "tell application id \"com.apple.Safari\" to return URL of front document"
        } else {
            return ""
        }
        if scripts[bundle] == nil { scripts[bundle] = NSAppleScript(source: source) }
        guard let script = scripts[bundle] else { return "" }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        return error == nil ? (result.stringValue ?? "") : ""
    }

    // MARK: sampling

    func currentSample() -> [String: Any] {
        let idle = idleSeconds()
        let locked = screenLocked()
        var app = "", bundle = "", title = "", url = ""
        if !locked, let front = NSWorkspace.shared.frontmostApplication {
            app = front.localizedName ?? ""
            bundle = front.bundleIdentifier ?? ""
            title = windowTitle(pid: front.processIdentifier)
            url = browserURL(bundle: bundle)
        }
        return [
            "ts": (Date().timeIntervalSince1970 * 1000).rounded() / 1000,
            "app": app, "bundle": bundle, "title": title, "url": url,
            "idle": (idle * 10).rounded() / 10, "locked": locked,
        ]
    }

    func tick() {
        let s = currentSample()
        let idle = s["idle"] as? Double ?? 0
        let bucket = idleThresholds.firstIndex(where: { idle < $0 }) ?? idleThresholds.count
        let key = ["app", "bundle", "title", "url", "locked"].map { "\(s[$0] ?? "")" }.joined(separator: "\u{1f}")
        let now = Date()
        if key != lastKey || bucket != lastBucket || now.timeIntervalSince(lastWrite) >= heartbeatInterval {
            append(s, at: now)
            lastKey = key
            lastBucket = bucket
            lastWrite = now
        }
    }

    /// Marks sleep / lock so the matcher knows this machine went away on purpose.
    func mark(_ event: String) {
        let now = Date()
        append(["ts": now.timeIntervalSince1970, "event": event], at: now)
        lastKey = ""  // force a fresh sample on the next tick
    }

    func append(_ object: [String: Any], at date: Date) {
        let dir = cfg.root.appendingPathComponent("events").appendingPathComponent(cfg.machine)
        let file = dir.appendingPathComponent("\(dayFormatter.string(from: date)).jsonl")
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: file.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                fm.createFile(atPath: file.path, contents: nil)
            }
            // Open, append, close every time: never hold a file open in iCloud Drive.
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            FileHandle.standardError.write("tt-recorder: write failed: \(error)\n".data(using: .utf8)!)
        }
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.mark("sleep")
        }
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.mark("screen_sleep")
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lastKey = ""
        }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.mark("locked") }

        tick()
        timer = Timer.scheduledTimer(withTimeInterval: sampleInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }
}

let cfg = loadConfig()
let recorder = Recorder(cfg: cfg)

let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
if !AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) {
    FileHandle.standardError.write(
        "tt-recorder: Accessibility permission not granted yet; window titles stay blank until it is.\n"
            .data(using: .utf8)!)
}

if cfg.once {
    let data = try! JSONSerialization.data(withJSONObject: recorder.currentSample(), options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
    exit(0)
}

// Run as a faceless app so NSWorkspace keeps the frontmost app up to date.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
recorder.start()
app.run()
