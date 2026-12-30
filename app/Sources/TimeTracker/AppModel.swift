import AppKit
import ServiceManagement
import SwiftUI
import TimeTrackerCore
import UserNotifications

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case today, review, conversations, testDay, rules
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "Today"
        case .review: return "Review"
        case .conversations: return "Conversations"
        case .testDay: return "Test a Day"
        case .rules: return "Rules"
        }
    }
    var symbol: String {
        switch self {
        case .today: return "clock"
        case .review: return "checklist"
        case .conversations: return "bubble.left.and.text.bubble.right"
        case .testDay: return "checkmark.seal"
        case .rules: return "text.book.closed"
        }
    }
}

/// Everything the menu bar panel and windows show, and the actions behind their buttons.
@MainActor
final class AppModel: ObservableObject {
    /// The one model, for the app delegate when no window has been opened yet.
    static weak var shared: AppModel?
    /// The sidebar's selection, bound straight to the sidebar list (the standard pattern; a computed
    /// binding here made the list push stale selections back).
    @Published var sidebarSelection: AppSection? = .today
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
    @Published var lastError: String? {
        didSet {
            guard let e = lastError else { return }
            // Cancelled work (a closed window ending its task) isn't an error worth showing.
            if e.contains("CancellationError") || e.contains("cancelled") || e.contains("canceled") {
                lastError = nil
                return
            }
            Files.appendLine(["at": Date().timeIntervalSince1970, "error": e],
                             to: Paths.localDir.appendingPathComponent("errors.jsonl"))
        }
    }
    @Published var running = false
    @Published var hasAccessibility = Recorder.hasAccessibility
    @Published var clickUpUser: String?
    @Published var catalogLoading = false

    // Timer: ClickUp's running timer, from any device
    @Published var timer: TimeEntry? { didSet { updateElapsed() } }
    /// "1:23:45" for the menu bar, updated every second while a timer runs.
    @Published var timerElapsed = ""
    private var elapsedTicker: Timer?
    @Published var timerBusy = false
    @Published var sorting = false
    @Published var lastSort: SortResult?
    @Published var timerNotice: String?
    @Published var billableOverrides: [String: Bool] = [:]

    // Column order and visibility for the lists, remembered between launches.
    @Published var todayColumns = AppModel.loadColumns(TimeEntry.self, "todayColumns") {
        didSet { AppModel.saveColumns(todayColumns, "todayColumns") }
    }
    @Published var reviewColumns = AppModel.loadColumns(EntryRow.self, "reviewColumns") {
        didSet { AppModel.saveColumns(reviewColumns, "reviewColumns") }
    }
    @Published var pendingDelete: PendingDelete?
    @Published var conversationSelected: String?
    @Published var conversationsVersion = 0

    struct ConversationRow: Identifiable {
        let ref: ContextRef
        let link: ContextAssignment?
        var id: String { ref.key }
    }

    /// Conversations you've linked to a project, and recent ones not linked yet.
    var conversationRows: [ConversationRow] {
        _ = conversationsVersion
        let links = ContextMemory.all()
        var refs = ContextMemory.seen()
        for (k, a) in links where refs[k] == nil { refs[k] = ContextRef(key: k, label: a.label) }
        return refs.values.map { ConversationRow(ref: $0, link: links[$0.key]) }
            .sorted { ($0.link == nil ? 0 : 1, $0.ref.label.lowercased()) < ($1.link == nil ? 0 : 1, $1.ref.label.lowercased()) }
    }

    func link(_ ref: ContextRef, to task: ClickTask) {
        ContextMemory.set(ref, task: task)
        conversationsVersion += 1
    }

    func unlink(_ ref: ContextRef) {
        ContextMemory.forget(ref.key)
        conversationsVersion += 1
    }

    struct PendingDelete: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let action: () async -> Void
    }

    static func loadColumns<T>(_ type: T.Type, _ key: String) -> TableColumnCustomization<T> {
        guard let data = UserDefaults.standard.data(forKey: key),
              let c = try? JSONDecoder().decode(TableColumnCustomization<T>.self, from: data) else { return .init() }
        return c
    }

    static func saveColumns<T>(_ c: TableColumnCustomization<T>, _ key: String) {
        if let data = try? JSONEncoder().encode(c) { UserDefaults.standard.set(data, forKey: key) }
    }

    func confirmDelete(entry e: TimeEntry) {
        pendingDelete = PendingDelete(title: "Delete this time entry from ClickUp?",
                                      detail: "\(e.taskName), \(fmtDay(e.start)), \(fmtClockRange(e.start, e.end))") { [weak self] in
            await self?.deleteEntry(e)
        }
    }

    func confirmDelete(row r: EntryRow) {
        guard r.entryID != nil else { dismiss(r); return }  // not in ClickUp yet: just skip it
        pendingDelete = PendingDelete(title: "Delete this time entry from ClickUp?",
                                      detail: "\(r.taskName.isEmpty ? "Unsorted" : r.taskName), \(fmtDay(r.start)), \(fmtClockRange(r.start, r.end))") { [weak self] in
            await self?.deleteReviewed(r)
        }
    }
    private var watchedPlaceholderID: String?
    private var watchedPlaceholderStart: Double = 0
    private var pollTimer: Timer?
    private var lastAwayCheck: Double = 0
    private var nudgedAway = false
    private var untrackedSince: Double?
    private var nudgedUntracked = false
    private var notifications: NotificationHandler?

    private var recorder: Recorder!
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
        notifications = NotificationHandler(model: self)
        QA.install(self)  // at launch, so checks work even if the menu bar icon is hidden
        startTimerPolling()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.hasAccessibility = Recorder.hasAccessibility }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        Task { await refresh() }
        AppModel.shared = self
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
    /// Read from the Keychain once and kept in memory: reading it on every redraw made any Keychain
    /// prompt freeze the app.
    private lazy var clickUpToken: String? = Keychain.get(Keychain.clickUp)
    var hasClickUpToken: Bool { clickUpToken != nil }
    var claudePath: String? { Classifier.findClaude(config) }

    /// Today's total including the timer that's running now, like ClickUp's. Updates every second
    /// while a timer runs (the view refreshes with `timerElapsed`).
    var trackedToday: Double {
        let dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let now = Date().timeIntervalSince1970
        var total = todayEntries.filter { $0.id != timer?.id }.reduce(0) { $0 + max(0, $1.end - max($1.start, dayStart)) }
        if let t = timer { total += max(0, now - max(t.start, dayStart)) }
        return total
    }

    var pauseLabel: String? {
        guard config.isPaused else { return nil }
        if !config.recording { return "Paused" }
        guard let until = config.pausedUntil else { return "Paused" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(Date(timeIntervalSince1970: until)) ? "h:mm a" : "EEE h:mm a"
        return "Paused until \(f.string(from: Date(timeIntervalSince1970: until)))"
    }

    func clickUp() -> ClickUp? {
        guard let token = clickUpToken else { return nil }
        return ClickUp(token: token, teamID: config.teamID)
    }

    // MARK: settings side effects

    private func configChanged(_ old: AppConfig) {
        if config.postsToClickUp != old.postsToClickUp, config.postsToClickUp { Rules.ensureExists() }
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
        reviewItems = (Matcher.flaggedRows() + ReviewQueue.all()).sorted { $0.start < $1.start }
        let today = Date.dayString(Date())
        autoEntryIDs = Set(Ledger.rows(day: today).filter { $0.undone != true }.compactMap(\.entryID))
        guard let cu = clickUp() else { return }
        do {
            let (start, end) = Activity.dayBounds(Date())
            todayEntries = try await cu.timeEntries(start: start, end: end).sorted { $0.start > $1.start }
            if config.teamID.isEmpty { config.teamID = cu.teamID }
            if catalog == nil || catalog?.isStale == true {
                // Its own task: closing the panel or window mustn't cancel a refresh halfway.
                Task { await self.loadCatalog(cu) }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Shows the saved task list straight away, and refreshes it from ClickUp in the background when
    /// it's more than a few hours old (or when asked).
    func loadCatalog(_ cu: ClickUp? = nil, force: Bool = false) async {
        if let cached = Files.readJSON(Catalog.self, from: Paths.catalogFile) {
            if catalog == nil { catalog = cached }
            if !force && !cached.isStale { return }
        }
        guard !catalogLoading, let cu = cu ?? clickUp() else { return }
        catalogLoading = true
        defer { catalogLoading = false }
        do {
            let built = try await Catalog.build(cu, lookbackDays: config.catalogLookbackDays,
                                                defaultBillable: config.defaultBillable)
            try? Files.writeJSON(built, to: Paths.catalogFile)
            catalog = built
        } catch {
            lastError = "Couldn't refresh your ClickUp tasks: \(error.localizedDescription)"
        }
    }

    // MARK: matching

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
        let (dayStart, dayEnd) = Activity.dayBounds(day)
        let meetings = await granolaMeetings(start: dayStart, end: dayEnd)
        return try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: catalog, model: model, dryRun: true,
                                            meetings: meetings)
    }

    // MARK: timer

    var timerOnPlaceholder: Bool { timer?.taskID == config.placeholderTaskID }

    private func updateElapsed() {
        guard let t = timer else {
            elapsedTicker?.invalidate()
            elapsedTicker = nil
            timerElapsed = ""
            return
        }
        func tick() {
            let secs = max(0, Int(Date().timeIntervalSince1970 - t.start))
            timerElapsed = String(format: "%d:%02d:%02d", secs / 3600, (secs % 3600) / 60, secs % 60)
        }
        tick()
        if elapsedTicker == nil {
            elapsedTicker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let t = self.timer else { return }
                    let secs = max(0, Int(Date().timeIntervalSince1970 - t.start))
                    self.timerElapsed = String(format: "%d:%02d:%02d", secs / 3600, (secs % 3600) / 60, secs % 60)
                }
            }
        }
    }

    func startTimerPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pollTimer() }
        }
        Task { await pollTimer() }
    }

    /// Follows ClickUp's timer wherever it's started or stopped, and looks after forgotten timers.
    func pollTimer() async {
        checkUntracked()
        guard let cu = clickUp(), !timerBusy else { return }
        let current: TimeEntry?
        do { current = try await cu.currentTimer() } catch { return }
        timer = current
        if let cur = current, cur.taskID == config.placeholderTaskID {
            if watchedPlaceholderID != cur.id {
                watchedPlaceholderID = cur.id
                watchedPlaceholderStart = cur.start
                nudgedAway = false
            }
            await checkAway(cur)
        } else if let id = watchedPlaceholderID {
            // Stopped somewhere else (ClickUp web, phone, another Mac). The Mac that sorts for the
            // others picks it up; a Mac whose own Stop button ended it already did.
            watchedPlaceholderID = nil
            if config.postsToClickUp {
                await sortFinished(entryID: id, start: watchedPlaceholderStart, end: nil, forgotten: false)
            }
        }
    }

    func startTimer() async {
        guard let cu = clickUp() else { lastError = "Add your ClickUp token in Settings › Accounts."; return }
        timerBusy = true
        defer { timerBusy = false }
        do {
            let started = try await cu.startTimer(taskID: config.placeholderTaskID,
                                                  description: "TimeTracker block, sorted when the timer stops",
                                                  billable: false)
            timer = started
            watchedPlaceholderID = started?.id
            watchedPlaceholderStart = started?.start ?? Date().timeIntervalSince1970
            nudgedAway = false
            untrackedSince = nil
            nudgedUntracked = false
            timerNotice = nil
        } catch {
            lastError = "Couldn't start the timer: \(error.localizedDescription)"
        }
    }

    func stopTimer() async {
        guard let cu = clickUp(), let running = timer else { return }
        timerBusy = true
        defer { timerBusy = false }
        do {
            let stopped = try await cu.stopTimer()
            timer = nil
            if running.taskID == config.placeholderTaskID {
                watchedPlaceholderID = nil
                Task { await sortFinished(entryID: running.id, start: running.start,
                                          end: stopped?.end ?? Date().timeIntervalSince1970, forgotten: false) }
            }
        } catch {
            lastError = "Couldn't stop the timer: \(error.localizedDescription)"
        }
    }

    /// Whether you were in a call in the last few minutes before `time` on any Mac.
    func recentCall(before time: Double) -> Bool {
        let samples = Activity.loadSamples(root: Paths.sharedDir, day: Date(timeIntervalSince1970: time)).samples
        return samples.contains { !$0.call.isEmpty && $0.ts <= time && $0.ts >= time - 300 }
    }

    /// Your Granola meetings in a time window, if a Granola key is saved. Failures don't stop a sort.
    func granolaMeetings(start: Double, end: Double) async -> [Granola.Meeting] {
        guard let key = Keychain.get(Granola.keychainService) else { return [] }
        do { return try await Granola.meetings(start: start, end: end, key: key) }
        catch { lastError = "Couldn't read Granola meetings: \(error.localizedDescription)"; return [] }
    }

    /// Sorts a finished block onto the right tasks and replaces the placeholder entry.
    func sortFinished(entryID: String, start: Double, end: Double?, forgotten: Bool) async {
        guard let cu = clickUp() else { return }
        // Only one Mac sorts a block.
        let claims = Paths.sharedDir.appendingPathComponent("sorting", isDirectory: true)
        try? FileManager.default.createDirectory(at: claims, withIntermediateDirectories: true)
        let claim = claims.appendingPathComponent(entryID)
        if FileManager.default.fileExists(atPath: claim.path) { return }
        FileManager.default.createFile(atPath: claim.path, contents: Data(config.machineName.utf8))

        sorting = true
        defer { sorting = false }
        // Give other Macs a moment to sync the end of the block through iCloud. If the block ended in a
        // call, wait longer: Granola only shares a meeting once its notes are done, a few minutes later.
        let endedInCall = recentCall(before: end ?? Date().timeIntervalSince1970)
        if endedInCall { timerNotice = "Waiting a few minutes for Granola to finish the meeting notes, then sorting." }
        try? await Task.sleep(nanoseconds: (endedInCall ? 300 : 45) * 1_000_000_000)
        if endedInCall { timerNotice = nil }
        var blockEnd = end ?? Date().timeIntervalSince1970
        if end == nil {
            let entries = (try? await cu.timeEntries(start: start - 60, end: Date().timeIntervalSince1970)) ?? []
            guard let entry = entries.first(where: { $0.id == entryID }) else { return }  // already sorted elsewhere
            blockEnd = entry.end
        }
        await loadCatalog(cu)
        guard let catalog else { lastError = "Couldn't sort the block: your task list hasn't loaded."; return }
        do {
            let meetings = await granolaMeetings(start: start, end: blockEnd)
            let result = try await Matcher.sortBlock(start: start, end: blockEnd, placeholderEntryID: entryID, cfg: config,
                                                     clickUp: cu, catalog: catalog, model: config.model, meetings: meetings)
            if result.keptPlaceholder && forgotten {
                try? await cu.deleteTimeEntry(entryID)  // a forgotten timer with no activity: nothing to log
            }
            lastSort = result
            let flagged = result.flaggedCount
            if result.keptPlaceholder {
                notify(forgotten ? "Your timer was left running with no activity; nothing was logged."
                                 : "No activity was recorded for that block, so it stays on the placeholder task.")
            } else {
                notify("Logged \(fmtDuration(result.postedMinutes * 60)) as \(result.posted.count) entr\(result.posted.count == 1 ? "y" : "ies")"
                       + (flagged > 0 ? ", \(flagged) to check at the end of the day." : "."))
            }
        } catch {
            lastError = "Couldn't sort the block (it's still on the placeholder task): \(error.localizedDescription)"
        }
        await refresh()
    }

    /// Away from every Mac with the timer running: nudge, and after a long time treat it as forgotten.
    private func checkAway(_ cur: TimeEntry) async {
        let now = Date().timeIntervalSince1970
        guard now - lastAwayCheck >= 60 else { return }
        lastAwayCheck = now
        var samples: [Sample] = []
        var day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: cur.start))
        while day.timeIntervalSince1970 < now {
            samples += Activity.loadSamples(root: Paths.sharedDir, day: day).samples
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }
        let lastActive = max(cur.start, Activity.timeline(samples, config).last?.end ?? cur.start)
        let away = now - lastActive
        if away >= config.forgottenTimerMinutes * 60 {
            guard config.postsToClickUp, let cu = clickUp() else { return }  // one Mac makes the call
            _ = try? await cu.stopTimer()
            timer = nil
            watchedPlaceholderID = nil
            timerNotice = "Your timer was left running. It was stopped and only time up to \(fmtClock(lastActive)) was logged."
            await sortFinished(entryID: cur.id, start: cur.start, end: lastActive, forgotten: true)
        } else if away >= config.timerNudgeMinutes * 60 {
            if !nudgedAway {
                nudgedAway = true
                notifications?.ask("Timer still running", "You've been away for \(Int(away / 60)) minutes. Stop the timer?",
                                   action: NotificationHandler.stop)
            }
        } else {
            nudgedAway = false
        }
    }

    /// Working with no timer running: suggest starting one, once per stretch.
    private func checkUntracked() {
        guard timer == nil, !config.isPaused, let s = now, !s.app.isEmpty else {
            untrackedSince = nil
            nudgedUntracked = false
            return
        }
        let t = Date().timeIntervalSince1970
        if s.idle > 300 {
            untrackedSince = nil
            nudgedUntracked = false
        } else if let since = untrackedSince {
            if !nudgedUntracked && t - since >= config.untrackedNudgeMinutes * 60 {
                nudgedUntracked = true
                notifications?.ask("No timer running", "You've been working for \(Int((t - since) / 60)) minutes. Start the timer?",
                                   action: NotificationHandler.start)
            }
        } else if s.idle < 60 {
            untrackedSince = t
        }
    }

    // MARK: review & undo

    /// Review: an entry already in ClickUp moves to `task`; an older, unposted one is logged to it.
    func accept(_ item: EntryRow, task: ClickTask? = nil) async {
        guard let cu = clickUp() else { lastError = "Add your ClickUp token in Settings › Accounts."; return }
        let chosen = task ?? catalog?.tasks[item.taskID]
        guard let chosen else { lastError = "Pick a task for this entry first."; return }
        do {
            if item.entryID != nil {
                try await Matcher.fix(item, task: chosen, cfg: config, clickUp: cu)
            } else {
                try await Matcher.accept(item, task: chosen, cfg: config, clickUp: cu)
            }
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    /// Review: a posted entry is right as it is; an older, unposted one isn't logged.
    func dismiss(_ item: EntryRow) {
        if item.entryID != nil { Matcher.markReviewed(item, catalog: catalog) } else { ReviewQueue.remove(item) }
        reviewItems.removeAll { $0.id == item.id }
    }

    /// Move any entry to another task. If TimeTracker logged it, this also teaches the rules.
    func moveEntry(_ entry: TimeEntry, to task: ClickTask) async {
        guard let cu = clickUp() else { return }
        do {
            let day = Date.dayString(Date(timeIntervalSince1970: entry.start))
            if let row = Ledger.rows(day: day).last(where: { $0.entryID == entry.id }) {
                try await Matcher.fix(row, task: task, cfg: config, clickUp: cu)
            } else {
                try await cu.updateTimeEntry(entry.id, taskID: task.id, billable: task.billable ?? entry.billable)
            }
        } catch { lastError = "Couldn't move the entry: \(error.localizedDescription)" }
        await refresh()
    }

    /// Flip an entry between billable and non-billable in ClickUp.
    func toggleBillable(entryID: String, to billable: Bool) async {
        guard let cu = clickUp() else { return }
        do {
            try await cu.setBillable(entryID, billable)
            billableOverrides[entryID] = billable
        } catch { lastError = "Couldn't change billable: \(error.localizedDescription)" }
        await refresh()
    }

    /// Billable for a review row: what you set here, else the task's billable setting.
    func billable(for row: EntryRow) -> Bool? {
        if let id = row.entryID, let b = billableOverrides[id] { return b }
        if let id = row.entryID, let e = todayEntries.first(where: { $0.id == id }) { return e.billable }
        return catalog?.tasks[row.taskID]?.billable
    }

    /// Review: this entry wasn't work. Remove it from ClickUp.
    func deleteReviewed(_ row: EntryRow) async {
        guard let cu = clickUp(), let id = row.entryID else { return }
        do {
            try await cu.deleteTimeEntry(id)
            var r = row
            r.undone = true
            Ledger.append(r)
        } catch { lastError = error.localizedDescription }
        await refresh()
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
        clickUpToken = Keychain.get(Keychain.clickUp)
        objectWillChange.send()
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
