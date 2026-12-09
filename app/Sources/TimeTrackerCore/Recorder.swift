import AppKit
import ApplicationServices
import CoreAudio

/// Notes what's in front of you every few seconds and appends it to this Mac's file in iCloud Drive:
///   TimeTracker/events/<machine>/<YYYY-MM-DD>.jsonl
/// Metadata only: app, window title, browser URL, idle time. No screenshots, no keystrokes.
public final class Recorder {
    public static let sampleInterval: TimeInterval = 5
    static let heartbeat: TimeInterval = 30
    static let idleThresholds: [Double] = [30, 120, 300, 600, 1800]
    static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.brave.Browser",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi",
    ]

    public var config: () -> AppConfig
    public var onSample: ((Sample) -> Void)?
    var timer: Timer?
    var scripts: [String: NSAppleScript] = [:]
    var lastKey = ""
    var lastBucket = -1
    var lastWrite = Date.distantPast
    var wasPaused = false
    var lastCounts: (keys: UInt32, clicks: UInt32, scrolls: UInt32)?
    var webAreas: [pid_t: (window: AXUIElement, area: AXUIElement)] = [:]
    var manualAccessibility: Set<pid_t> = []
    let claudeCode = ClaudeCodeWatcher()
    var ticks = 0
    var lastCall: (app: String, title: String) = ("", "")
    var lastRemote: (window: String, app: String, text: String, at: Double) = ("", "", "", 0)
    var readingRemote = false
    var observers: [NSObjectProtocol] = []

    public init(config: @escaping () -> AppConfig) {
        self.config = config
    }

    public static var hasAccessibility: Bool { AXIsProcessTrusted() }

    public static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.mark("sleep")
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.mark("screen_sleep")
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lastKey = ""
        })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.mark("locked")
        })
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: signals

    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static func screenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    static func windowTitle(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let win = window, CFGetTypeID(win) == AXUIElementGetTypeID() else { return "" }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success
        else { return "" }
        return (title as? String) ?? ""
    }

    func browserURL(bundle: String) -> String {
        let source: String
        if Self.chromium.contains(bundle) {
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

    /// How many keys, clicks and scrolls happened since the previous written line.
    /// Counts only: which keys were pressed is never seen or stored.
    static func inputCounters() -> (keys: UInt32, clicks: UInt32, scrolls: UInt32) {
        func c(_ t: CGEventType) -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: t) }
        return (c(.keyDown), c(.leftMouseDown) &+ c(.rightMouseDown), c(.scrollWheel))
    }

    static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    /// Title and address of the page shown inside an app built on web technology (Claude, Descript, Figma).
    /// Their window title rarely says which conversation or project is open; the page title does.
    func webPage(pid: pid_t) -> (title: String, url: String)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if !manualAccessibility.contains(pid) {
            // Electron apps only build their accessibility tree when asked to.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            manualAccessibility.insert(pid)
        }
        guard let w = Self.attr(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        let window = w as! AXUIElement

        func read(_ area: AXUIElement) -> (String, String)? {
            let title = Self.attr(area, kAXTitleAttribute) as? String ?? ""
            var url = ""
            if let u = Self.attr(area, kAXURLAttribute) {
                url = (u as? URL)?.absoluteString ?? (u as? String) ?? ""
            }
            return title.isEmpty && url.isEmpty ? nil : (title, url)
        }
        if let cached = webAreas[pid], CFEqual(cached.window, window), let page = read(cached.area) { return page }

        // Find the pages: breadth-first, a few hundred elements at most, not descending into a page.
        // Some apps (Claude) have several, e.g. a title-bar page called "Claude" and the main page;
        // prefer the one whose title isn't just the app's name, then the one with the longest address.
        var queue: [AXUIElement] = [window]
        var seen = 0
        var found: [(area: AXUIElement, title: String, url: String)] = []
        while !queue.isEmpty && seen < 500 {
            let e = queue.removeFirst()
            seen += 1
            if Self.attr(e, kAXRoleAttribute) as? String == "AXWebArea" {
                if let page = read(e) { found.append((e, page.0, page.1)) }
                continue
            }
            queue += (Self.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        let best = found.max { a, b in
            let aTitled = !a.title.isEmpty && a.title != appName, bTitled = !b.title.isEmpty && b.title != appName
            if aTitled != bTitled { return !aTitled }
            return a.url.count < b.url.count
        }
        guard let best else { return nil }
        webAreas[pid] = (window, best.area)
        return (best.title, best.url)
    }

    // MARK: calls

    /// Whether any microphone on this Mac is being used by any app. Call apps keep the microphone
    /// open while you're muted, so this stays on for the whole call. No permission needed.
    static func microphoneInUse() -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return false }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else { return false }
        for device in devices {
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            var running = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &running, 0, nil, &valueSize, &value) == noErr, value != 0 { return true }
        }
        return false
    }

    static func windowTitles(bundle: String) -> [String] {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return [] }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.5)
        let windows = (attr(el, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        return windows.compactMap { attr($0, kAXTitleAttribute) as? String }
    }

    func browserTabURLs() -> [String] {
        var urls: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, Self.chromium.contains(id) || id == "com.apple.Safari" else { continue }
            let source = "tell application id \"\(id)\" to get URL of every tab of every window"
            var error: NSDictionary?
            guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil else { continue }
            func collect(_ d: NSAppleEventDescriptor) {
                if d.numberOfItems == 0 { if let s = d.stringValue { urls.append(s) }; return }
                for i in 1...d.numberOfItems { if let item = d.atIndex(i) { collect(item) } }
            }
            collect(result)
        }
        return urls
    }

    /// The call you're in, if any: a meeting window that's open (works muted, camera off, or behind
    /// other windows), or a call app plus the microphone being in use.
    func activeCall() -> (app: String, title: String)? {
        if let t = Self.windowTitles(bundle: "us.zoom.xos").first(where: { $0.contains("Zoom Meeting") || $0.contains("Zoom Webinar") }) {
            return ("Zoom", t)
        }
        guard Self.microphoneInUse() else { return nil }
        for bundle in ["com.microsoft.teams2", "com.microsoft.teams"] {
            if let t = Self.windowTitles(bundle: bundle).first(where: { $0.localizedCaseInsensitiveContains("meeting") || $0.localizedCaseInsensitiveContains("call") }) {
                return ("Microsoft Teams", t)
            }
        }
        if let t = Self.windowTitles(bundle: "com.tinyspeck.slackmacgap").first(where: { $0.localizedCaseInsensitiveContains("huddle") }) {
            return ("Slack huddle", t)
        }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.FaceTime").isEmpty {
            return ("FaceTime", "")
        }
        if let meet = browserTabURLs().first(where: { $0.contains("meet.google.com/") && !$0.hasSuffix("meet.google.com/") }) {
            return ("Google Meet", Activity.shortURL(meet))
        }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").isEmpty {
            return ("Zoom", "")
        }
        return nil
    }

    public func currentSample() -> Sample {
        let cfg = config()
        let idle = Self.idleSeconds()
        let locked = Self.screenLocked()
        var s = Sample(ts: (Date().timeIntervalSince1970 * 1000).rounded() / 1000, machine: cfg.machineName,
                       idle: (idle * 10).rounded() / 10, locked: locked)
        if !locked, let front = NSWorkspace.shared.frontmostApplication {
            s.app = front.localizedName ?? ""
            s.bundle = front.bundleIdentifier ?? ""
            if Activity.isPrivate(bundle: s.bundle, url: "", cfg) {
                s.app = "(private)"
                return s
            }
            s.title = Self.windowTitle(pid: front.processIdentifier)
            s.url = browserURL(bundle: s.bundle)
            if cfg.webTitleBundles.contains(s.bundle), let page = webPage(pid: front.processIdentifier) {
                if !page.title.isEmpty && page.title != s.app { s.title = page.title }
                if page.url.hasPrefix("http") { s.url = page.url }
            }
            if Activity.isPrivate(bundle: s.bundle, url: s.url, cfg) {
                s.title = ""
                s.url = ""
                s.app = "(private)"
            }
        }
        return s
    }

    func tick() {
        let cfg = config()
        if cfg.isPaused {
            if !wasPaused { mark("paused") }
            wasPaused = true
            return
        }
        wasPaused = false
        ticks += 1
        if cfg.claudeCodePrompts && ticks % 6 == 1 {  // every ~30 seconds
            for e in claudeCode.poll(includeText: cfg.claudeCodePromptText) {
                append(e, at: Date(timeIntervalSince1970: (e["ts"] as? Double) ?? Date().timeIntervalSince1970))
            }
        }
        var s = currentSample()
        if ticks % 3 == 1 {  // every ~15 seconds
            let call = activeCall()
            lastCall = (call?.app ?? "", call?.title ?? "")
        }
        s.call = lastCall.app
        s.callTitle = lastCall.title
        if cfg.readJumpDesktop, RemoteScreen.isJump(bundle: s.bundle, app: s.app) {
            let now = Date().timeIntervalSince1970
            // A different machine (within one 5-second tick), or 10 seconds on the same one: read again.
            if !readingRemote && (lastRemote.window != s.title || now - lastRemote.at >= 10) {
                readingRemote = true
                let bundle = s.bundle, window = s.title
                Task { @MainActor [weak self] in
                    let r = await RemoteScreen.read(bundle: bundle, machineName: window)
                    self?.lastRemote = (window, r?.app ?? "", r?.text ?? "", Date().timeIntervalSince1970)
                    self?.readingRemote = false
                }
            }
            if lastRemote.window == s.title {
                s.remoteApp = lastRemote.app
                s.remoteText = lastRemote.text
            }
        }
        onSample?(s)
        let bucket = Self.idleThresholds.firstIndex { s.idle < $0 } ?? Self.idleThresholds.count
        let key = [s.app, s.bundle, s.title, s.url, String(s.locked), s.call, s.callTitle, s.remoteApp, s.remoteText]
            .joined(separator: "\u{1f}")
        let now = Date()
        if key != lastKey || bucket != lastBucket || now.timeIntervalSince(lastWrite) >= Self.heartbeat {
            let counts = Self.inputCounters()
            let prev = lastCounts ?? counts
            lastCounts = counts
            append([
                "ts": s.ts, "app": s.app, "bundle": s.bundle, "title": s.title, "url": s.url,
                "idle": s.idle, "locked": s.locked, "call": s.call, "callTitle": s.callTitle,
                "remoteApp": s.remoteApp, "remoteText": s.remoteText,
                "keys": Int(counts.keys &- prev.keys), "clicks": Int(counts.clicks &- prev.clicks),
                "scrolls": Int(counts.scrolls &- prev.scrolls),
            ], at: now)
            lastKey = key
            lastBucket = bucket
            lastWrite = now
        }
    }

    /// Marks sleep / lock / pause so the matcher knows this Mac went away on purpose.
    func mark(_ event: String) {
        let now = Date()
        append(["ts": now.timeIntervalSince1970, "event": event], at: now)
        lastKey = ""
    }

    func append(_ object: [String: Any], at date: Date) {
        let machine = config().machineName.replacingOccurrences(of: "/", with: "-")
        let file = Paths.eventsDir.appendingPathComponent(machine).appendingPathComponent("\(Date.dayString(date)).jsonl")
        Files.appendLine(object, to: file)
    }
}
