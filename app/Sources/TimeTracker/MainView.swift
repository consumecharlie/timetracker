import SwiftUI
import TimeTrackerCore

/// The main window: Apple's standard sidebar layout (NavigationSplitView) with the system inspector.
/// The toolbar holds the same buttons on every page; page-specific controls sit in a bar on the page.
struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            page
                .navigationTitle(model.section.title)
                .navigationSubtitle(subtitle)
                .toolbar { MainToolbar() }
                .inspector(isPresented: $model.showInspector) {
                    InspectorPane()
                        .inspectorColumnWidth(min: 280, ideal: 340, max: 520)
                }
        }
        .frame(minWidth: 900, minHeight: 560)
        .onAppear { model.mainWindowOpened() }
        .onDisappear { model.mainWindowClosed() }
        .task { await model.refresh() }
    }

    @ViewBuilder var page: some View {
        switch model.section {
        case .today: TodayView()
        case .review: ReviewView()
        case .conversations: ConversationsView()
        case .testDay: TestDayView()
        case .rules: RulesView()
        }
    }

    var subtitle: String {
        switch model.section {
        case .today:
            return "\(fmtDuration(model.trackedToday)) tracked" + (model.lastRun.map { " · synced \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
        case .review: return model.reviewItems.isEmpty ? "All caught up" : "\(model.reviewItems.count) waiting"
        case .testDay: return model.testResult.map { "\($0.day) · \($0.model.capitalized)" } ?? "Nothing is posted"
        case .rules: return "Plain-English rules Claude follows"
        case .conversations:
            let n = model.conversationRows.filter { $0.link == nil }.count
            return n == 0 ? "Every conversation is linked" : "\(n) not linked to a project yet"
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section {
                ForEach([AppSection.today, .review]) { s in
                    Label(s.title, systemImage: s.symbol)
                        .badge(s == .review ? model.reviewItems.count : 0)
                        .tag(s)
                }
            }
            Section("Tuning") {
                ForEach([AppSection.conversations, .testDay, .rules]) { s in
                    Label(s.title, systemImage: s.symbol).tag(s)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarStatus().padding(10) }
    }
}

/// The same buttons on every page, in the same places (the sidebar toggle comes from the system).
struct MainToolbar: ToolbarContent {
    @EnvironmentObject var model: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if model.isPaused {
                    Button("Resume Recording") { model.resume() }
                } else {
                    Button("Pause for 30 Minutes") { model.pause(minutes: 30) }
                    Button("Pause for 1 Hour") { model.pause(minutes: 60) }
                    Button("Pause Until Tomorrow") { model.pause(minutes: nil) }
                }
            } label: {
                Label(model.isPaused ? "Resume Recording" : "Pause Recording", systemImage: model.isPaused ? "record.circle" : "pause.circle")
            }
            .help(model.isPaused ? "Resume recording" : "Pause recording")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { if model.timer == nil { await model.startTimer() } else { await model.stopTimer() } }
            } label: {
                if let t = model.timer {
                    Label { Text(model.timerElapsed.isEmpty ? " " : model.timerElapsed).monospacedDigit() } icon: { Image(systemName: "stop.fill") }
                        .labelStyle(.titleAndIcon)
                } else {
                    Label("Start Timer", systemImage: "play.fill")
                }
            }
            .disabled(model.timerBusy || !model.hasClickUpToken)
            .help(model.timer == nil ? "Start timer" : "Stop timer and sort the time onto your tasks")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { withAnimation(.snappy) { model.showInspector.toggle() } } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help(model.showInspector ? "Hide inspector" : "Show inspector")
        }
    }
}

/// The right-hand panel: details of whatever is selected on the current page.
struct InspectorPane: View {
    @EnvironmentObject var model: AppModel

    var content: some View {
        Group {
            switch model.section {
            case .today:
                if let id = model.todaySelected, let e = model.todayEntries.first(where: { $0.id == id }) {
                    EntryInspector(entry: e).id(e.id)
                } else { empty("Select an entry to see its details.") }
            case .review:
                if let id = model.reviewSelected, let item = model.reviewItems.first(where: { $0.id == id }) {
                    ReviewInspector(item: item) { model.reviewSelected = model.reviewItems.first(where: { $0.id != id })?.id }
                        .id(item.id)
                } else { empty("Select an entry to choose its task.") }
            case .testDay:
                if let id = model.testSelected, let r = testRows(model.testResult).first(where: { $0.id == id })?.row {
                    TestInspector(row: r, correction: model.testCorrections[r.id]) { task in
                        model.testCorrections[r.id] = task
                        Rules.addCorrection(r, chosen: task)
                        model.testSaved += 1
                    }
                    .id(r.id)
                } else { empty("Select a row to see why, and correct it.") }
            case .rules:
                RulesHelp()
            case .conversations:
                if let id = model.conversationSelected, let row = model.conversationRows.first(where: { $0.id == id }) {
                    ConversationInspector(row: row).id(row.id)
                } else { empty("Select a conversation to link it to a project.") }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var body: some View {
        // Give the contents exactly the space the window has. Without this, the task list inside
        // reports the height of every task and stretches the whole window layout off-screen.
        GeometryReader { geo in
            content
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
        }
    }

    func empty(_ text: String) -> some View {
        ContentUnavailableView("No Selection", systemImage: "sidebar.right", description: Text(text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)  // centered, level with the page's empty state
    }
}

/// A glass bar at the top of a page for that page's own controls.
struct PageBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        GlassGroup(spacing: 10) {
            HStack(spacing: 10) { content }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .glassCard(cornerRadius: 16)
        .padding([.horizontal, .top], 12)
        .padding(.bottom, 6)
    }
}

/// Recording state at the bottom of the sidebar.
struct SidebarStatus: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.isPaused ? "pause.circle.fill" : "record.circle")
                .foregroundStyle(model.isPaused ? Color.secondary : Color.red)
                .symbolEffect(.pulse, options: .repeating, isActive: !model.isPaused)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.pauseLabel ?? "Recording").font(.callout.weight(.medium))
                Text(model.config.machineName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .glassCard(cornerRadius: 12)
    }
}

// MARK: - Today

struct TodayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.todayEntries.isEmpty {
            ContentUnavailableView(model.hasClickUpToken ? "Nothing logged yet today" : "Connect ClickUp",
                                   systemImage: "clock",
                                   description: Text(model.hasClickUpToken ? "Entries appear here as they're posted."
                                                     : "Add your ClickUp token in Settings › Accounts."))
        } else {
            todayTable
        }
    }

    var todayTable: some View {
        // Drag headers to reorder; right-click a header to hide or show columns.
        Table(model.todayEntries, selection: $model.todaySelected, columnCustomization: $model.todayColumns) {
            TableColumn("Status") { e in StatusMark(name: e.statusName, color: e.statusColor, type: e.statusType) }
                .width(44).customizationID("status")
            TableColumn("Task") { e in
                // Always two lines at a fixed height: rows of different heights made the table glitch.
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.taskName).lineLimit(1)
                    Text(e.listName.isEmpty ? " " : e.listName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(height: 32, alignment: .leading)
            }
            .width(min: 160, ideal: 240).customizationID("task")
            TableColumn("Date") { e in Text(fmtDay(e.start)) }
                .width(min: 76, ideal: 84).customizationID("date")
            TableColumn("Time") { e in Text(timeRange(e.start, e.end)).monospacedDigit() }
                .width(min: 170, ideal: 180).customizationID("time")
            TableColumn("$") { e in
                BillableToggle(billable: e.billable) { Task { await model.toggleBillable(entryID: e.id, to: !e.billable) } }
            }
            .width(28).customizationID("billable")
            TableColumn("Duration") { e in Text(e.running ? "Running" : fmtDuration(e.duration)).monospacedDigit() }
                .width(min: 64, ideal: 74).customizationID("duration")
            TableColumn("Logged by") { e in
                let auto = model.autoEntryIDs.contains(e.id) || e.isAuto
                Pill(text: auto ? "TimeTracker" : "You", tint: auto ? .brandGreen : nil)
            }
            .width(min: 80, ideal: 100).customizationID("loggedBy")
            TableColumn("Note") { e in Text(e.description).foregroundStyle(.secondary).lineLimit(1).help(e.description) }
                .width(min: 80, ideal: 140).customizationID("note")
            TableColumn("") { e in DeleteButton { model.confirmDelete(entry: e) }.disabled(e.running) }
                .width(28).customizationID("delete")
        }
        .deleteConfirmation()
    }
}

/// Everything about one of today's entries, with the same fixes as Review: change the task,
/// switch billable, delete.
struct EntryInspector: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = ReviewInspectorLocal()
    let entry: TimeEntry

    var chosen: ClickTask? { s.chosen ?? model.catalog?.tasks[entry.taskID] }
    var changed: Bool { (chosen?.id ?? entry.taskID) != entry.taskID }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusMark(name: entry.statusName, color: entry.statusColor, type: entry.statusType)
                    Text(entry.taskName).font(.title3.weight(.semibold)).lineLimit(2)
                }
                InspectorRow(label: "Project", value: entry.listName)
                InspectorRow(label: "Time", value: "\(fmtDay(entry.start)), \(timeRange(entry.start, entry.end)) · \(entry.running ? "running" : fmtDuration(entry.duration))")
                if !entry.description.isEmpty { InspectorRow(label: "Note", value: entry.description) }
                HStack(spacing: 6) {
                    BillableToggle(billable: model.billableOverrides[entry.id] ?? entry.billable) {
                        Task { await model.toggleBillable(entryID: entry.id, to: !(model.billableOverrides[entry.id] ?? entry.billable)) }
                    }
                    Text((model.billableOverrides[entry.id] ?? entry.billable) ? "Billable" : "Not billable")
                        .foregroundStyle(.secondary)
                    Spacer()
                    let auto = model.autoEntryIDs.contains(entry.id) || entry.isAuto
                    Pill(text: auto ? "Logged by TimeTracker" : "Logged by you", tint: auto ? .brandGreen : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Text(changed ? "Move to" : "Task").font(.caption).foregroundStyle(.secondary)
            if let chosen, changed {
                VStack(alignment: .leading, spacing: 1) {
                    Text(chosen.name).font(.headline)
                    if !chosen.location.isEmpty { Text(chosen.location).font(.caption).foregroundStyle(.secondary) }
                }
            }
            TaskSearchList(selectedID: chosen?.id) { s.chosen = $0 }
            GlassGroup {
                HStack {
                    Button("Delete") { model.confirmDelete(entry: entry) }
                        .glassButton()
                        .disabled(entry.running)
                    Spacer()
                    if s.busy { ProgressView().controlSize(.small) }
                    Button {
                        guard let chosen else { return }
                        Task { s.busy = true; await model.moveEntry(entry, to: chosen); s.busy = false; s.chosen = nil }
                    } label: { Label("Move to This Task", systemImage: "arrow.right") }
                    .brandGlassButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!changed || s.busy || entry.running)
                }
            }
            if entry.running {
                Text("This is the running timer. Stop it to change or delete the entry.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .deleteConfirmation()
    }
}

// MARK: - Review

struct ReviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.reviewItems.isEmpty {
            ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                   description: Text("Entries TimeTracker isn't sure about will wait here for you."))
        } else {
            reviewTable
        }
    }

    var reviewTable: some View {
        // Drag headers to reorder; right-click a header to hide or show columns.
        Table(model.reviewItems, selection: $model.reviewSelected, columnCustomization: $model.reviewColumns) {
            TableColumn("Status") { r in
                if let t = model.catalog?.tasks[r.taskID] {
                    StatusMark(name: t.status, color: t.statusColor, type: t.statusType)
                }
            }
            .width(44).customizationID("status")
            TableColumn("Task") { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.taskName.isEmpty ? "No suggestion" : r.taskName).lineLimit(1)
                        .foregroundStyle(r.taskName.isEmpty ? .secondary : .primary)
                    Text(r.description.isEmpty ? " " : r.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(height: 32, alignment: .leading)
                .help(r.description)
            }
            .width(min: 160, ideal: 240).customizationID("task")
            TableColumn("Date") { r in Text(fmtDay(r.start)) }
                .width(min: 76, ideal: 84).customizationID("date")
            TableColumn("Time") { r in Text(timeRange(r.start, r.end)).monospacedDigit() }
                .width(min: 170, ideal: 180).customizationID("time")
            TableColumn("$") { r in
                let b = model.billable(for: r)
                if let id = r.entryID {
                    BillableToggle(billable: b) { Task { await model.toggleBillable(entryID: id, to: !(b ?? false)) } }
                } else {
                    BillableToggle(billable: b)  // not in ClickUp yet: follows the task you pick
                }
            }
            .width(28).customizationID("billable")
            TableColumn("Duration") { r in Text(fmtDuration(r.end - r.start)).monospacedDigit() }
                .width(min: 64, ideal: 74).customizationID("duration")
            TableColumn("Apps") { r in Text(r.apps.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1).help(r.apps.joined(separator: ", ")) }
                .width(min: 80, ideal: 160).customizationID("apps")
            TableColumn("Sure") { r in ConfidenceBadge(value: r.confidence) }
                .width(min: 60, ideal: 70).customizationID("sure")
            TableColumn("") { r in DeleteButton { model.confirmDelete(row: r) } }
                .width(28).customizationID("delete")
        }
        .deleteConfirmation()
        .onAppear { if model.reviewSelected == nil { model.reviewSelected = model.reviewItems.first?.id } }
    }
}

/// Full details of one unsure entry, a task search, and Log / Skip.
struct ReviewInspector: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = ReviewInspectorLocal()
    let item: EntryRow
    var done: () -> Void

    var chosen: ClickTask? { s.chosen ?? model.catalog?.tasks[item.taskID] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(item.description).font(.title3.weight(.semibold)).lineLimit(3)
                InspectorRow(label: "Time", value: "\(fmtDay(item.start)), \(timeRange(item.start, item.end)) · \(Int(item.minutes.rounded())) min")
                InspectorRow(label: "Why TimeTracker suggested this", value: item.reason)
                InspectorRow(label: "Apps", value: item.apps.joined(separator: ", "))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Text(item.entryID != nil ? "Logged to" : "Log to").font(.caption).foregroundStyle(.secondary)
            if let chosen {
                VStack(alignment: .leading, spacing: 1) {
                    Text(chosen.name).font(.headline)
                    if !chosen.location.isEmpty { Text(chosen.location).font(.caption).foregroundStyle(.secondary) }
                }
            }
            TaskSearchList(selectedID: chosen?.id) { s.chosen = $0 }
            GlassGroup {
                HStack {
                    let posted = item.entryID != nil
                    let changed = (chosen?.id ?? item.taskID) != item.taskID
                    if posted {
                        Button("Delete") { Task { await model.deleteReviewed(item); done() } }
                            .glassButton()
                            .help("This wasn't work: remove the entry from ClickUp")
                    } else {
                        Button("Skip") { model.dismiss(item); done() }
                            .glassButton()
                            .help("Don't log this time")
                    }
                    Spacer()
                    if s.busy { ProgressView().controlSize(.small) }
                    if posted && !changed {
                        Button { model.dismiss(item); done() } label: { Label("Looks Right", systemImage: "checkmark") }
                            .brandGlassButton()
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button {
                            Task { s.busy = true; await model.accept(item, task: chosen); s.busy = false; done() }
                        } label: { Label(posted ? "Move to This Task" : "Log Time", systemImage: posted ? "arrow.right" : "checkmark") }
                        .brandGlassButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen == nil || s.busy)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

final class ReviewInspectorLocal: ObservableObject {
    @Published var chosen: ClickTask?
    @Published var busy = false
}

// MARK: - Conversations

/// Your Claude conversations and Claude Code projects, and the project each one belongs to. Time in a
/// linked conversation always goes to that project.
struct ConversationsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let rows = model.conversationRows
        if rows.isEmpty {
            ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.text.bubble.right",
                                   description: Text("Claude chats and Claude Code projects you work in show up here after a timer block is sorted."))
        } else {
            Table(rows, selection: $model.conversationSelected) {
                TableColumn("Conversation") { r in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.ref.label).lineLimit(1)
                        Text(r.ref.key.hasPrefix("folder:") ? "Claude Code folder" : r.ref.key.hasPrefix("claude-code:") ? "Claude Code session" : "Claude chat")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(height: 32, alignment: .leading)
                }
                .width(min: 220, ideal: 320)
                TableColumn("Project") { r in
                    Text(r.link?.listName ?? "Not linked").foregroundStyle(r.link == nil ? .secondary : .primary).lineLimit(1)
                }
                .width(min: 140, ideal: 220)
                TableColumn("Task") { r in Text(r.link?.taskName ?? "—").foregroundStyle(.secondary).lineLimit(1) }
                    .width(min: 120, ideal: 200)
            }
        }
    }
}

struct ConversationInspector: View {
    @EnvironmentObject var model: AppModel
    let row: AppModel.ConversationRow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.ref.label).font(.title3.weight(.semibold)).lineLimit(3)
            if let link = row.link {
                InspectorRow(label: "Linked to", value: "\(link.taskName) · \(link.listName)")
                Text("Time in this conversation goes to this project. If that task is closed, it goes to the project's current stage.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Not linked yet. Pick the task this conversation is for; its time will go there from now on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            TaskSearchList(selectedID: row.link?.taskID) { model.link(row.ref, to: $0) }
            if row.link != nil {
                Button("Unlink") { model.unlink(row.ref) }.glassButton()
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Test a Day

func testRows(_ result: RunResult?) -> [TestRow] {
    guard let r = result else { return [] }
    return (r.posted.map { TestRow(row: $0, bucket: "Auto") } + r.review.map { TestRow(row: $0, bucket: "Ask") }
            + r.personal.map { TestRow(row: $0, bucket: "Skip") }).sorted { $0.row.start < $1.row.start }
}

struct TestDayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                DatePicker("Day", selection: $model.testDate, in: ...Date(), displayedComponents: .date)
                    .fixedSize()
                Picker("Model", selection: $model.testModel) {
                    ForEach(models, id: \.0) { Text($0.1).tag($0.0) }
                }
                .fixedSize()
                Spacer()
                if model.testRunning { ProgressView().controlSize(.small) }
                Button { Task { await model.runTest() } } label: { Label("Run Test", systemImage: "play.fill") }
                    .brandGlassButton()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.testRunning)
            }
            if model.testRunning {
                ProgressView("Asking Claude about \(model.testDate.formatted(date: .abbreviated, time: .omitted))…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let r = model.testResult, !testRows(r).isEmpty {
                TestSummary(result: r, corrections: model.testSaved).padding(.horizontal, 12).padding(.vertical, 6)
                Table(testRows(model.testResult), selection: $model.testSelected) {
                    TableColumn("Date") { r in Text(fmtDay(r.row.start)) }.width(min: 80, ideal: 90)
                    TableColumn("Time") { r in Text(timeRange(r.row.start, r.row.end)).monospacedDigit() }.width(min: 160, ideal: 180)
                    TableColumn("Min") { r in Text("\(Int(r.row.minutes.rounded()))").monospacedDigit() }.width(min: 34, ideal: 40)
                    TableColumn("Would") { r in
                        Pill(text: r.bucket, tint: r.bucket == "Auto" ? .green : r.bucket == "Ask" ? .orange : nil)
                    }
                    .width(min: 50, ideal: 56)
                    TableColumn("Suggested") { r in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.testCorrections[r.id]?.name ?? (r.row.taskName.isEmpty ? r.row.kind : r.row.taskName)).lineLimit(1)
                            Text(r.row.description.isEmpty ? " " : r.row.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(height: 32, alignment: .leading)
                    }
                    .width(min: 240, ideal: 420)
                    TableColumn("Sure") { r in ConfidenceBadge(value: r.row.confidence) }.width(min: 60, ideal: 70)
                    TableColumn("Your timer") { r in
                        if let m = r.row.matchesActual {
                            Label(r.row.actualTaskName ?? "", systemImage: m ? "checkmark.circle.fill" : "arrow.left.arrow.right.circle")
                                .foregroundStyle(m ? .green : .secondary)
                                .lineLimit(2)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 140, ideal: 220)
                }
            } else if let r = model.testResult {
                ContentUnavailableView("No activity to test", systemImage: "calendar.badge.exclamationmark",
                                       description: Text(r.segments == 0 ? "TimeTracker has no recorded activity for \(r.day)." : "Nothing on \(r.day) needed an entry."))
            } else {
                ContentUnavailableView("Test a Day", systemImage: "checkmark.seal",
                                       description: Text("Pick a day and a model above, then Run Test. Nothing is posted; each entry is shown next to what your own timer said."))
            }
        }
        .alert("Test failed", isPresented: Binding(get: { model.testError != nil }, set: { if !$0 { model.testError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.testError ?? "") }
    }
}

struct TestRow: Identifiable { let row: EntryRow; let bucket: String; var id: String { row.id } }


struct TestSummary: View {
    let result: RunResult
    let corrections: Int

    var body: some View {
        GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                stat(title: "Agreed with your timer",
                     value: result.accuracy.map { $0.total > 0 ? "\(Int(($0.agree / $0.total * 100).rounded()))%" : "—" } ?? "—",
                     detail: result.accuracy.map { "of \(fmtDuration($0.total * 60)) you logged" } ?? "nothing logged to compare")
                stat(title: "Would post", value: "\(result.posted.count)", detail: fmtDuration(result.posted.reduce(0) { $0 + $1.minutes } * 60))
                stat(title: "Would ask you", value: "\(result.review.count)", detail: fmtDuration(result.review.reduce(0) { $0 + $1.minutes } * 60))
                stat(title: "Corrections saved", value: "\(corrections)", detail: "added to your rules")
                stat(title: "Model", value: result.model.capitalized, detail: "\(result.usage.total.formatted()) tokens")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func stat(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minWidth: 140, alignment: .leading)
        .glassCard(cornerRadius: 14)
    }
}

struct TestInspector: View {
    @EnvironmentObject var model: AppModel
    let row: EntryRow
    let correction: ClickTask?
    var onCorrect: (ClickTask) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(row.description).font(.title3.weight(.semibold)).lineLimit(3)
                InspectorRow(label: "Time", value: "\(fmtDay(row.start)), \(timeRange(row.start, row.end)) · \(Int(row.minutes.rounded())) min")
                InspectorRow(label: "Suggested", value: row.taskName.isEmpty ? row.kind : row.taskName + (row.location.isEmpty ? "" : " · " + row.location))
                InspectorRow(label: "Why", value: row.reason)
                InspectorRow(label: "Apps", value: row.apps.joined(separator: ", "))
                InspectorRow(label: "Your timer", value: row.actualTaskName ?? "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack {
                Text("Correct task").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let correction { Label(correction.name, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
            }
            Text("Picking a different task adds a correction to your rules, so TimeTracker learns.")
                .font(.caption).foregroundStyle(.secondary)
            TaskSearchList(selectedID: correction?.id ?? row.taskID) { task in
                if task.id != row.taskID { onCorrect(task) }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Rules

struct RulesView: View {
    @StateObject private var s = RulesLocal()

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                Label(s.saved ? "Saved to iCloud Drive" : "Unsaved changes",
                      systemImage: s.saved ? "checkmark.icloud" : "pencil.circle")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Revert") { load() }.glassButton().disabled(s.saved)
                Button("Save") { save() }
                    .brandGlassButton()
                    .keyboardShortcut("s")
                    .disabled(s.saved)
            }
            TextEditor(text: $s.text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(12)
        }
        .onAppear(perform: load)
    }

    func load() {
        Rules.ensureExists()
        s.text = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        s.original = s.text
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
        try? s.text.write(to: Paths.rulesFile, atomically: true, encoding: .utf8)
        s.original = s.text
    }
}

/// Inspector for the Rules page: how rules work.
struct RulesHelp: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("How rules work").font(.title3.weight(.semibold))
                Text("Claude reads these every time it matches your activity, and follows them over its own judgment.")
                Text("Write them the way you'd explain it to a new teammate, for example:")
                Text("• Frame.io reviews for NGTL projects go to that project's Post-Production Review.\n• Anything in the n8n-workflows folder is Automating.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Corrections you make in Review and Test a Day are added at the bottom automatically.")
            }
            .padding()
        }
    }
}

final class RulesLocal: ObservableObject {
    @Published var text = ""
    @Published var original = ""
    /// Unsaved only when the text really differs from what's on disk.
    var saved: Bool { text == original }
}
