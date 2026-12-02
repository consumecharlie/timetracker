import SwiftUI
import TimeTrackerCore

/// The main window: a sidebar of sections, each with an inspector on the right.
struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) {
                Section {
                    ForEach([AppSection.today, .review]) { s in
                        Label(s.title, systemImage: s.symbol)
                            .badge(s == .review ? model.reviewItems.count : 0)
                            .tag(s)
                    }
                }
                Section("Tuning") {
                    ForEach([AppSection.testDay, .rules]) { s in
                        Label(s.title, systemImage: s.symbol).tag(s)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            .safeAreaInset(edge: .bottom) { SidebarStatus().padding(10) }
        } detail: {
            switch model.section {
            case .today: TodayView()
            case .review: ReviewView()
            case .testDay: TestDayView()
            case .rules: RulesView()
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .onAppear { model.mainWindowOpened() }
        .onDisappear { model.mainWindowClosed() }
        .task { await model.refresh() }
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

/// Toolbar items every section shares.
struct CommonToolbar: ToolbarContent {
    @EnvironmentObject var model: AppModel

    // Separate items, so each button gets its own glass shape with space between.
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
                Label(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill")
            }
            .help(model.isPaused ? "Resume recording" : "Pause recording")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { Task { await model.runMatcher() } } label: {
                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!model.config.postsToClickUp || model.running)
            .help(model.config.postsToClickUp ? "Match new activity and post confident entries now"
                                              : "Turn on posting in Settings › Matching to sync")
        }
    }
}

// MARK: - Today

struct TodayView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = SelectionLocal()

    var body: some View {
        Table(model.todayEntries, selection: $s.selected) {
            TableColumn("Time") { e in Text(timeRange(e.start, e.end)).monospacedDigit() }
                .width(min: 90, ideal: 100)
            TableColumn("Task") { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.taskName)
                    if !e.listName.isEmpty { Text(e.listName).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .width(min: 220, ideal: 380)
            TableColumn("Duration") { e in Text(e.running ? "Running" : fmtDuration(e.duration)).monospacedDigit() }
                .width(min: 70, ideal: 80)
            TableColumn("Logged by") { e in
                let auto = model.autoEntryIDs.contains(e.id) || e.isAuto
                Pill(text: auto ? "TimeTracker" : "You", tint: auto ? .accentColor : nil)
            }
            .width(min: 90, ideal: 110)
            TableColumn("Note") { e in Text(e.description).foregroundStyle(.secondary).lineLimit(2) }
        }
        .overlay {
            if model.todayEntries.isEmpty {
                ContentUnavailableView(model.hasClickUpToken ? "Nothing logged yet today" : "Connect ClickUp",
                                       systemImage: "clock",
                                       description: Text(model.hasClickUpToken ? "Entries appear here as they're posted."
                                                         : "Add your ClickUp token in Settings › Accounts."))
            }
        }
        .navigationTitle("Today")
        .navigationSubtitle("\(fmtDuration(model.trackedToday)) tracked" + (model.lastRun.map { " · synced \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
        .toolbar {
            CommonToolbar()
            ToolbarItem { InspectorToggle(isOn: $s.inspector) }
        }
        .inspector(isPresented: $s.inspector) {
            Group {
                if let id = s.selected, let e = model.todayEntries.first(where: { $0.id == id }) {
                    EntryInspector(entry: e)
                } else {
                    ContentUnavailableView("No Selection", systemImage: "sidebar.right", description: Text("Select an entry to see its details."))
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
    }
}

struct EntryInspector: View {
    @EnvironmentObject var model: AppModel
    let entry: TimeEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(entry.taskName).font(.title3.weight(.semibold))
                InspectorRow(label: "Project", value: entry.listName)
                InspectorRow(label: "Time", value: "\(timeRange(entry.start, entry.end)) · \(fmtDuration(entry.duration))")
                InspectorRow(label: "Note", value: entry.description)
                InspectorRow(label: "Billable", value: entry.billable ? "Yes" : "No")
                if model.autoEntryIDs.contains(entry.id) || entry.isAuto {
                    Button(role: .destructive) { Task { await model.deleteEntry(entry) } } label: {
                        Label("Delete Entry", systemImage: "trash")
                    }
                    .glassButton()
                }
            }
            .padding()
        }
    }
}

struct InspectorToggle: View {
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
            .help(isOn ? "Hide inspector" : "Show inspector")
    }
}

final class SelectionLocal: ObservableObject {
    @Published var selected: String? = nil
    @Published var inspector = true
}

// MARK: - Review

struct ReviewView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = SelectionLocal()

    var body: some View {
        Table(model.reviewItems, selection: $s.selected) {
            TableColumn("Time") { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(timeRange(r.start, r.end)).monospacedDigit()
                    Text(r.day).font(.caption).foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 100)
            TableColumn("Minutes") { r in Text("\(Int(r.minutes.rounded()))").monospacedDigit() }.width(min: 50, ideal: 60)
            TableColumn("What happened") { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.description).lineLimit(2)
                    Text(r.apps.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(min: 220, ideal: 380)
            TableColumn("Suggested") { r in Text(r.taskName.isEmpty ? "No suggestion" : r.taskName).foregroundStyle(r.taskName.isEmpty ? .secondary : .primary) }
                .width(min: 140, ideal: 200)
            TableColumn("Sure") { r in ConfidenceBadge(value: r.confidence) }.width(min: 60, ideal: 70)
        }
        .overlay {
            if model.reviewItems.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                       description: Text("Entries TimeTracker isn't sure about will wait here for you."))
            }
        }
        .navigationTitle("Review")
        .navigationSubtitle(model.reviewItems.isEmpty ? "" : "\(model.reviewItems.count) waiting")
        .toolbar {
            CommonToolbar()
            ToolbarItem { InspectorToggle(isOn: $s.inspector) }
        }
        .inspector(isPresented: $s.inspector) {
            Group {
                if let id = s.selected, let item = model.reviewItems.first(where: { $0.id == id }) {
                    ReviewInspector(item: item) { s.selected = nil }
                        .id(item.id)
                } else {
                    ContentUnavailableView("No Selection", systemImage: "sidebar.right",
                                           description: Text("Select an entry to choose its task."))
                }
            }
            .inspectorColumnWidth(min: 320, ideal: 380, max: 520)
        }
        .onAppear { if s.selected == nil { s.selected = model.reviewItems.first?.id } }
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
                Text(item.description).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                InspectorRow(label: "Time", value: "\(item.day) · \(timeRange(item.start, item.end)) · \(Int(item.minutes.rounded())) min")
                InspectorRow(label: "Why TimeTracker suggested this", value: item.reason)
                InspectorRow(label: "Apps", value: item.apps.joined(separator: ", "))
            }
            Divider()
            Text("Log to").font(.caption).foregroundStyle(.secondary)
            if let chosen {
                VStack(alignment: .leading, spacing: 1) {
                    Text(chosen.name).font(.headline)
                    if !chosen.location.isEmpty { Text(chosen.location).font(.caption).foregroundStyle(.secondary) }
                }
            }
            TaskSearchList(selectedID: chosen?.id) { s.chosen = $0 }
                .frame(minHeight: 200)
            GlassGroup {
                HStack {
                    Button("Skip") { model.dismiss(item); done() }
                        .glassButton()
                        .help("Don't log this time")
                    Spacer()
                    if s.busy { ProgressView().controlSize(.small) }
                    Button {
                        Task { s.busy = true; await model.accept(item, task: chosen); s.busy = false; done() }
                    } label: { Label("Log Time", systemImage: "checkmark") }
                    .glassProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil || s.busy)
                }
            }
        }
        .padding()
    }
}

final class ReviewInspectorLocal: ObservableObject {
    @Published var chosen: ClickTask?
    @Published var busy = false
}

// MARK: - Test a Day

struct TestDayView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = TestDayLocal()

    var rows: [TestRow] {
        guard let r = model.testResult else { return [] }
        return (r.posted.map { TestRow(row: $0, bucket: "Auto") } + r.review.map { TestRow(row: $0, bucket: "Ask") }
                + r.personal.map { TestRow(row: $0, bucket: "Skip") }).sorted { $0.row.start < $1.row.start }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let r = model.testResult { TestSummary(result: r, corrections: s.saved).padding() }
            Table(rows, selection: $s.selected) {
                TableColumn("Time") { r in Text(timeRange(r.row.start, r.row.end)).monospacedDigit() }.width(min: 90, ideal: 100)
                TableColumn("Min") { r in Text("\(Int(r.row.minutes.rounded()))").monospacedDigit() }.width(min: 34, ideal: 40)
                TableColumn("Would") { r in
                    Pill(text: r.bucket, tint: r.bucket == "Auto" ? .green : r.bucket == "Ask" ? .orange : nil)
                }
                .width(min: 50, ideal: 56)
                TableColumn("Suggested") { r in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.corrections[r.id]?.name ?? (r.row.taskName.isEmpty ? r.row.kind : r.row.taskName))
                            .strikethrough(false)
                        Text(r.row.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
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
            .overlay {
                if model.testResult == nil && !model.testRunning {
                    ContentUnavailableView {
                        Label("Test a Day", systemImage: "checkmark.seal")
                    } description: {
                        Text("Pick a day and a model in the toolbar, then Run. Nothing is posted; each entry is shown next to what your own timer said.")
                    } actions: {
                        Button("Run Test") { Task { await model.runTest() } }.glassProminentButton()
                    }
                } else if model.testRunning {
                    ProgressView("Asking Claude about \(model.testDate.formatted(date: .abbreviated, time: .omitted))…")
                        .padding(24).glassCard()
                }
            }
        }
        .navigationTitle("Test a Day")
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                DatePicker("Day", selection: $model.testDate, in: ...Date(), displayedComponents: .date)
                    .labelsHidden()
                Picker("Model", selection: $model.testModel) {
                    ForEach(models, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await model.runTest() } } label: { Label("Run", systemImage: "play.fill") }
                    .disabled(model.testRunning)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            ToolbarItem { InspectorToggle(isOn: $s.inspector) }
        }
        .inspector(isPresented: $s.inspector) {
            Group {
                if let id = s.selected, let r = rows.first(where: { $0.id == id })?.row {
                    TestInspector(row: r, correction: s.corrections[r.id]) { task in
                        s.corrections[r.id] = task
                        Rules.addCorrection(r, chosen: task)
                        s.saved += 1
                    }
                    .id(r.id)
                } else {
                    ContentUnavailableView("No Selection", systemImage: "sidebar.right",
                                           description: Text("Select a row to see why, and correct it."))
                }
            }
            .inspectorColumnWidth(min: 320, ideal: 380, max: 520)
        }
        .alert("Test failed", isPresented: Binding(get: { model.testError != nil }, set: { if !$0 { model.testError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.testError ?? "") }
    }
}

struct TestRow: Identifiable { let row: EntryRow; let bucket: String; var id: String { row.id } }

final class TestDayLocal: ObservableObject {
    @Published var selected: String? = nil
    @Published var inspector = true
    @Published var corrections: [String: ClickTask] = [:]
    @Published var saved = 0
}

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
                Text(row.description).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                InspectorRow(label: "Time", value: "\(timeRange(row.start, row.end)) · \(Int(row.minutes.rounded())) min")
                InspectorRow(label: "Suggested", value: row.taskName.isEmpty ? row.kind : row.taskName + (row.location.isEmpty ? "" : " · " + row.location))
                InspectorRow(label: "Why", value: row.reason)
                InspectorRow(label: "Apps", value: row.apps.joined(separator: ", "))
                InspectorRow(label: "Your timer", value: row.actualTaskName ?? "")
            }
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
    }
}

// MARK: - Rules

struct RulesView: View {
    @StateObject private var s = RulesLocal()

    var body: some View {
        TextEditor(text: $s.text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding()
            .onChange(of: s.text) { _ in s.saved = false }
            .navigationTitle("Rules")
            .navigationSubtitle(s.saved ? "Plain-English rules Claude follows · saved to iCloud" : "Unsaved changes")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { load() } label: { Label("Revert", systemImage: "arrow.uturn.backward") }.disabled(s.saved)
                    Button { save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                        .keyboardShortcut("s")
                        .disabled(s.saved)
                }
            }
            .onAppear(perform: load)
    }

    func load() {
        Rules.ensureExists()
        s.text = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        s.saved = true
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
        try? s.text.write(to: Paths.rulesFile, atomically: true, encoding: .utf8)
        s.saved = true
    }
}

final class RulesLocal: ObservableObject {
    @Published var text = ""
    @Published var saved = true
}
