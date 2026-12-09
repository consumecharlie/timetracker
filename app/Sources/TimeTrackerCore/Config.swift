import Foundation

/// Everything the user can change. Stored per Mac in ~/Library/Application Support/TimeTracker/config.json.
public struct AppConfig: Codable, Equatable {
    // This Mac
    public var machineName: String = Host.current().localizedName ?? "Mac"
    public var recording: Bool = true
    public var pausedUntil: Double? = nil

    // Matching (only used on the Mac that posts)
    public var postsToClickUp: Bool = false
    public var autoPost: Bool = true
    public var model: String = "opus"            // Claude Code model alias: opus, sonnet, haiku
    public var confidenceThreshold: Double = 0.8
    public var intervalMinutes: Int = 30
    public var claudePath: String = ""

    // Timer: TimeTracker's play/stop runs ClickUp's timer on this placeholder task; stopping sorts the block.
    public var placeholderTaskID: String = "17tvzmuyc24"
    /// Away from every Mac this long with the timer running: nudge.
    public var timerNudgeMinutes: Double = 20
    /// Away this long: the timer was forgotten. It's stopped at the last moment you were active.
    public var forgottenTimerMinutes: Double = 120
    /// Working this long with no timer running: suggest starting one.
    public var untrackedNudgeMinutes: Double = 10
    /// Daily goal shown with today's total, like ClickUp's "6h 40m / 7h".
    public var dailyGoalHours: Double = 7
    /// Entries at or above this confidence aren't flagged for the end-of-day review.
    public var reviewBelowConfidence: Double = 0.8

    // ClickUp
    public var teamID: String = ""
    public var entryTag: String = "auto"
    public var defaultBillable: Bool = true
    public var catalogLookbackDays: Int = 30

    // Attention
    public var idleSeconds: Double = 180
    public var longIdleSeconds: Double = 1800
    public var longIdleBundles: [String] = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
        "com.adobe.PremierePro", "com.apple.QuickTimePlayerX", "com.frameio.frameio",
    ]
    public var longIdleHosts: [String] = [
        "meet.google.com", "zoom.us", "app.frame.io", "next.frame.io", "f.io", "teams.microsoft.com",
    ]

    // Apps whose window title says little: read the page title inside the window instead
    // (Claude's conversation name, the Descript project, the Figma file).
    public var webTitleBundles: [String] = ["com.anthropic.claudefordesktop", "com.descript.beachcube", "com.figma.Desktop"]
    // Claude Code: note each prompt's time and project folder; optionally the start of the prompt.
    public var claudeCodePrompts: Bool = true
    /// Read the top of the remote screen inside Jump Desktop windows (needs Screen Recording permission).
    public var readJumpDesktop: Bool = true
    public var claudeCodePromptText: Bool = true

    // Privacy: never recorded, never sent to Claude
    public var privateBundles: [String] = ["com.apple.Passwords", "com.1password.1password"]
    public var privateHosts: [String] = []

    // Entries
    /// Split entries wherever you switch apps (Claude only picks the task for each stretch).
    /// Off: Claude groups the activity itself.
    public var splitByApp: Bool = true
    /// App stretches shorter than this fold into the surrounding work (a quick look at Slack).
    public var appSwitchMinSeconds: Double = 120
    public var minEntrySeconds: Double = 60
    public var maxGapInsideEntrySeconds: Double = 300
    public var settleMinutes: Double = 10
    public var holdTrailingMinutes: Double = 10

    public init() {}

    public var isPaused: Bool {
        if !recording { return true }
        if let until = pausedUntil, until > Date().timeIntervalSince1970 { return true }
        return false
    }

    // Tolerate config files written by older versions: missing keys keep their defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ current: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? current
        }
        machineName = get(.machineName, machineName)
        recording = get(.recording, recording)
        pausedUntil = try? c.decodeIfPresent(Double.self, forKey: .pausedUntil)
        postsToClickUp = get(.postsToClickUp, postsToClickUp)
        autoPost = get(.autoPost, autoPost)
        model = get(.model, model)
        confidenceThreshold = get(.confidenceThreshold, confidenceThreshold)
        intervalMinutes = get(.intervalMinutes, intervalMinutes)
        claudePath = get(.claudePath, claudePath)
        placeholderTaskID = get(.placeholderTaskID, placeholderTaskID)
        timerNudgeMinutes = get(.timerNudgeMinutes, timerNudgeMinutes)
        forgottenTimerMinutes = get(.forgottenTimerMinutes, forgottenTimerMinutes)
        untrackedNudgeMinutes = get(.untrackedNudgeMinutes, untrackedNudgeMinutes)
        reviewBelowConfidence = get(.reviewBelowConfidence, reviewBelowConfidence)
        dailyGoalHours = get(.dailyGoalHours, dailyGoalHours)
        teamID = get(.teamID, teamID)
        entryTag = get(.entryTag, entryTag)
        defaultBillable = get(.defaultBillable, defaultBillable)
        catalogLookbackDays = get(.catalogLookbackDays, catalogLookbackDays)
        idleSeconds = get(.idleSeconds, idleSeconds)
        longIdleSeconds = get(.longIdleSeconds, longIdleSeconds)
        longIdleBundles = get(.longIdleBundles, longIdleBundles)
        longIdleHosts = get(.longIdleHosts, longIdleHosts)
        webTitleBundles = get(.webTitleBundles, webTitleBundles)
        claudeCodePrompts = get(.claudeCodePrompts, claudeCodePrompts)
        readJumpDesktop = get(.readJumpDesktop, readJumpDesktop)
        claudeCodePromptText = get(.claudeCodePromptText, claudeCodePromptText)
        privateBundles = get(.privateBundles, privateBundles)
        privateHosts = get(.privateHosts, privateHosts)
        splitByApp = get(.splitByApp, splitByApp)
        appSwitchMinSeconds = get(.appSwitchMinSeconds, appSwitchMinSeconds)
        minEntrySeconds = get(.minEntrySeconds, minEntrySeconds)
        maxGapInsideEntrySeconds = get(.maxGapInsideEntrySeconds, maxGapInsideEntrySeconds)
        settleMinutes = get(.settleMinutes, settleMinutes)
        holdTrailingMinutes = get(.holdTrailingMinutes, holdTrailingMinutes)
    }
}

public enum Paths {
    public static var localDir: URL {
        if let override = ProcessInfo.processInfo.environment["TT_LOCAL_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TimeTracker", isDirectory: true)
    }
    /// Shared by every Mac through iCloud Drive.
    public static var sharedDir: URL {
        if let override = ProcessInfo.processInfo.environment["TT_SHARED_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/TimeTracker", isDirectory: true)
    }
    public static var iCloudAvailable: Bool {
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path)
    }
    public static var configFile: URL { localDir.appendingPathComponent("config.json") }
    public static var stateFile: URL { localDir.appendingPathComponent("state.json") }
    public static var usageFile: URL { localDir.appendingPathComponent("usage.jsonl") }
    public static var catalogFile: URL { localDir.appendingPathComponent("catalog.json") }
    public static var eventsDir: URL { sharedDir.appendingPathComponent("events", isDirectory: true) }
    public static var reviewDir: URL { sharedDir.appendingPathComponent("review", isDirectory: true) }
    public static var logDir: URL { sharedDir.appendingPathComponent("log", isDirectory: true) }
    public static var rulesFile: URL { sharedDir.appendingPathComponent("rules.md") }
}

public enum ConfigStore {
    public static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: Paths.configFile),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else { return AppConfig() }
        return cfg
    }

    public static func save(_ cfg: AppConfig) {
        try? FileManager.default.createDirectory(at: Paths.localDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(cfg) { try? data.write(to: Paths.configFile, options: .atomic) }
    }
}

// MARK: - small file helpers

public enum Files {
    public static func appendLine(_ object: Any, to url: URL) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    public static func readLines(_ url: URL) -> [[String: Any]] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    public static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(value).write(to: url, options: .atomic)
    }

    public static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

public extension Date {
    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

public func fmtTime(_ ts: Double, seconds: Bool = false) -> String {
    let f = DateFormatter()
    f.dateFormat = seconds ? "HH:mm:ss" : "h:mm"
    return f.string(from: Date(timeIntervalSince1970: ts))
}

/// "Mon, Dec 7"
public func fmtDay(_ ts: Double) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "EEE, MMM d"
    return f.string(from: Date(timeIntervalSince1970: ts))
}

/// "4:41 pm"
public func fmtClock(_ ts: Double) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "h:mm a"
    f.amSymbol = "am"
    f.pmSymbol = "pm"
    return f.string(from: Date(timeIntervalSince1970: ts))
}

/// "4:41 pm - 4:44 pm EST"
public func fmtClockRange(_ start: Double, _ end: Double) -> String {
    let z = DateFormatter()
    z.locale = Locale(identifier: "en_US")
    z.dateFormat = "zzz"
    return "\(fmtClock(start)) - \(fmtClock(end)) \(z.string(from: Date(timeIntervalSince1970: start)))"
}

public func fmtDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
    if m > 0 { return "\(m)m" }
    return "\(s)s"
}
