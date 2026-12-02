import AppKit
import ServiceManagement
import SwiftUI
import TimeTrackerCore
import UserNotifications

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case today, review, testDay, rules
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "Today"
        case .review: return "Review"
        case .testDay: return "Test a Day"
        case .rules: return "Rules"
        }
    }
    var symbol: String {
        switch self {
        case .today: return "clock"
        case .review: return "checklist"
        case .testDay: return "checkmark.seal"
        case .rules: return "text.book.closed"
        }
    }
}

/// Everything the menu bar panel and windows show, and the actions behind their buttons.
@MainActor
final class AppModel: ObservableObject {
    /// The sidebar's selection, bound straight to the sidebar list (the standard pattern; a computed
    /// binding here made the list push stale selections back).
    @Published var sidebarSelection: AppSection? = .today {
        didSet {
            // TEMP QA: who changes the page
            let frames = Thread.callStackSymbols.prefix(14).joined(separator: "\n")
            Files.appendLine(["at": Date().timeIntervalSince1970, "from": "\(oldValue.map(\.rawValue) ?? "nil")",
                              "to": "\(sidebarSelection.map(\.rawValue) ?? "nil")", "stack": frames],
                             to: Paths.localDir.appendingPathComponent("qa/section-log.jsonl"))
        }
    }
    var section: AppSection {
        get { sidebarSelection ?? .today }
        set { sidebarSelection = newValue }
    }
    @Published var showSidebar = true
    @Published var showInspector = true
    @Published var todaySelected: String?
    @Published var reviewSelected: String?
    @Published var testSelected: String?
    @Published var testCorrections: [String: ClickTask] = [:]
    @Published var testSaved = 0
    @Published var testResult: RunResult?
    @Published var testRunning = false
    @Published var testError: String?
    @Published var testDate = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    @Published var testModel = "opus"
    @Published var config: AppConfig { didSet { if config != oldValue { ConfigStore.save(config); configChanged(oldValue) } } }
    @Published var now: Sample?
    @Published var todayEntries: [TimeEntry] = []
    @Published var autoEntryIDs: Set<String> = []
    @Published var reviewItems: [EntryRow] = []
    @Published var catalog: Catalog?
    @Published var lastRun: Date?
    @Published var lastRunSummary = ""
    @Published var lastError: String?
    @Published var running = false
    @Published var hasAccessibility = Recorder.hasAccessibility
    @Published var clickUpUser: String?

    private var recorder: Recorder!
    private var matchTimer: Timer?
    private var refreshTimer: Timer?

    init() {
        config = ConfigStore.load()
        testModel = config.model
        recorder = Recorder(config: { [weak self] in self?.config ?? AppConfig() })
        recorder.onSample = { [weak self] s in
            Task { @MainActor in self?.now = s }
        }
        recorder.start()
        if !Recorder.hasAccessibility { Recorder.requestAccessibility() }
        if config.postsToClickUp { Rules.ensureExists() }
        scheduleMatching()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.hasAccessibility = Recorder.hasAccessibility }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        Task { await refresh() }
    }

    // MARK: windows

    /// While the main window is open TimeTracker shows in the Dock and app switcher, like any app;
    /// when it closes it goes back to living in the menu bar.
    func mainWindowOpened() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func mainWindowClosed() {
        NSApp.setActivationPolicy(.accessory)
    }

    func runTest() async {
        testRunning = true
        testError = nil
        do {
            testResult = try await testDay(testDate, model: testModel)
            testSelected = nil
            testCorrections = [:]
            testSaved = 0
        } catch { testError = error.localizedDescription }
        testRunning = false
    }

    // MARK: derived

    var isPaused: Bool { config.isPaused }
    var hasClickUpToken: Bool { Keychain.get(Keychain.clickUp) != nil }
    var claudePath: String? { Classifier.findClaude(config) }

    var trackedToday: Double { todayEntries.reduce(0) { $0 + $1.duration } }

    var pauseLabel: String? {
        guard config.isPaused else { return nil }
        if !config.recording { return "Paused" }
        guard let until = config.pausedUntil else { return "Paused" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(Date(timeIntervalSince1970: until)) ? "h:mm a" : "EEE h:mm a"
        return "Paused until \(f.string(from: Date(timeIntervalSince1970: until)))"
    }

    func clickUp() -> ClickUp? {
        guard let token = Keychain.get(Keychain.clickUp) else { return nil }
        return ClickUp(token: token, teamID: config.teamID)
    }

    // MARK: settings side effects

    private func configChanged(_ old: AppConfig) {
        if config.postsToClickUp != old.postsToClickUp || config.intervalMinutes != old.intervalMinutes {
            if config.postsToClickUp { Rules.ensureExists() }
            scheduleMatching()
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "Couldn't change Open at Login: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }

    func pause(minutes: Double?) {
        if let minutes {
            config.pausedUntil = Date().timeIntervalSince1970 + minutes * 60
        } else {
            // until tomorrow morning
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
            config.pausedUntil = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: tomorrow)!.timeIntervalSince1970
        }
    }

    func resume() {
        config.pausedUntil = nil
        config.recording = true
    }

    // MARK: data

    func refresh() async {
        reviewItems = ReviewQueue.all()
        let today = Date.dayString(Date())
        autoEntryIDs = Set(Ledger.rows(day: today).filter { $0.undone != true }.compactMap(\.entryID))
        guard let cu = clickUp() else { return }
        do {
            let (start, end) = Activity.dayBounds(Date())
            todayEntries = try await cu.timeEntries(start: start, end: end).sorted { $0.start > $1.start }
            if config.teamID.isEmpty { config.teamID = cu.teamID }
            if catalog == nil || catalog?.isStale == true { await loadCatalog(cu) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadCatalog(_ cu: ClickUp? = nil, force: Bool = false) async {
        if !force, let cached = Files.readJSON(Catalog.self, from: Paths.catalogFile), !cached.isStale {
            catalog = cached
            return
        }
        guard let cu = cu ?? clickUp() else { return }
        do {
            let built = try await Catalog.build(cu, lookbackDays: config.catalogLookbackDays,
                                                defaultBillable: config.defaultBillable)
            try? Files.writeJSON(built, to: Paths.catalogFile)
            catalog = built
        } catch {
            lastError = "Couldn't load your ClickUp tasks: \(error.localizedDescription)"
        }
    }

    // MARK: matching

    func scheduleMatching() {
        matchTimer?.invalidate()
        matchTimer = nil
        guard config.postsToClickUp else { return }
        let interval = TimeInterval(max(5, config.intervalMinutes) * 60)
        matchTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runMatcher() }
        }
    }

    /// Process yesterday and today: post confident entries, queue the rest.
    func runMatcher() async {
        guard config.postsToClickUp, !running else { return }
        guard let cu = clickUp() else { lastError = "Add your ClickUp token in Settings › Accounts."; return }
        running = true
        defer { running = false }
        lastError = nil
        await loadCatalog(cu)
        guard let catalog else { return }
        let cfg = config
        var posted = 0, review = 0
        for offset in [-1, 0] {
            let day = Calendar.current.date(byAdding: .day, value: offset, to: Date())!
            do {
                let r = try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: catalog,
                                                     model: cfg.model, dryRun: false)
                posted += r.posted.count
                review += r.review.count
            } catch {
                lastError = error.localizedDescription
            }
        }
        lastRun = Date()
        lastRunSummary = posted + review == 0 ? "Nothing new" : "Posted \(posted), \(review) to review"
        if review > 0 { notify("\(review) time entr\(review == 1 ? "y needs" : "ies need") a quick look.") }
        await refresh()
    }

    /// Test a day without posting anything, compared against what you logged by hand.
    func testDay(_ day: Date, model: String) async throws -> RunResult {
        guard let cu = clickUp() else { throw ClickUpError(message: "Add your ClickUp token in Settings › Accounts.") }
        await loadCatalog(cu)
        guard let catalog else { throw ClickUpError(message: "Couldn't load your ClickUp tasks.") }
        var cfg = config
        cfg.autoPost = true
        return try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: catalog, model: model, dryRun: true)
    }

    // MARK: review & undo

    func accept(_ item: EntryRow, task: ClickTask? = nil) async {
        guard let cu = clickUp() else { lastError = "Add your ClickUp token in Settings › Accounts."; return }
        let chosen = task ?? catalog?.tasks[item.taskID]
        guard let chosen else { lastError = "Pick a task for this entry first."; return }
        do {
            try await Matcher.accept(item, task: chosen, cfg: config, clickUp: cu)
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    func dismiss(_ item: EntryRow) {
        ReviewQueue.remove(item)
        reviewItems.removeAll { $0.id == item.id }
    }

    func deleteEntry(_ entry: TimeEntry) async {
        guard let cu = clickUp() else { return }
        do { try await cu.deleteTimeEntry(entry.id) } catch { lastError = error.localizedDescription }
        await refresh()
    }

    func undo(day: Date) async -> Int {
        guard let cu = clickUp() else { return 0 }
        do {
            let n = try await Matcher.undo(day: Date.dayString(day), clickUp: cu)
            await refresh()
            return n
        } catch {
            lastError = error.localizedDescription
            return 0
        }
    }

    // MARK: accounts

    func saveClickUpToken(_ token: String) async {
        Keychain.set(Keychain.clickUp, token)
        guard let cu = clickUp() else { clickUpUser = nil; return }
        do {
            clickUpUser = try await cu.user().name
            config.teamID = try await cu.resolveTeamID()
            await loadCatalog(cu, force: true)
            await refresh()
        } catch {
            clickUpUser = nil
            lastError = "ClickUp didn't accept that token: \(error.localizedDescription)"
        }
    }

    func notify(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "TimeTracker"
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
