import SwiftUI
import TimeTrackerCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            MatchingTab().tabItem { Label("Matching", systemImage: "sparkles") }
            TestDayTab().tabItem { Label("Test a Day", systemImage: "checkmark.seal") }
            AccountsTab().tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            PrivacyTab().tabItem { Label("Privacy", systemImage: "hand.raised") }
            RulesTab().tabItem { Label("Rules", systemImage: "list.bullet.rectangle") }
        }
        .frame(minWidth: 760, idealWidth: 1100, minHeight: 560, idealHeight: 780)
    }
}

let models: [(String, String)] = [("opus", "Opus (most accurate)"), ("sonnet", "Sonnet (lighter on your plan)"),
                                  ("haiku", "Haiku (lightest, least accurate)")]

// MARK: - General

struct GeneralTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("This Mac") {
                TextField("Name", text: $model.config.machineName)
                Toggle("Record activity on this Mac", isOn: $model.config.recording)
                Toggle("Open TimeTracker at login", isOn: Binding(get: { model.launchAtLogin },
                                                                  set: { model.launchAtLogin = $0 }))
            }
            Section("Permissions") {
                HStack {
                    Image(systemName: model.hasAccessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.hasAccessibility ? .green : .orange)
                    Text(model.hasAccessibility ? "Accessibility is on: window titles are recorded."
                                                : "Accessibility is off: only app names are recorded.")
                    Spacer()
                    if !model.hasAccessibility {
                        Button("Open Settings") {
                            Recorder.requestAccessibility()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
                Text("Browsers ask once whether TimeTracker may read the current tab. Click OK so it can see which site or Frame.io review you're on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                LabeledContent("Shared folder", value: Paths.iCloudAvailable ? "iCloud Drive › TimeTracker" : "iCloud Drive is off on this Mac")
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Paths.sharedDir)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Matching

struct MatchingTab: View {
    @StateObject private var s = MatchingTabLocal()
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("This Mac posts time entries to ClickUp", isOn: $model.config.postsToClickUp)
                Text("Turn this on for one Mac only: the one that's on most of the day. Every Mac records; this one does the matching for all of them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Claude") {
                Picker("Model", selection: $model.config.model) {
                    ForEach(models, id: \.0) { Text($0.1).tag($0.0) }
                }
                Text("Runs through Claude Code on your Claude plan. Use Test a Day to compare models on a real day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Posting") {
                Toggle("Post confident entries automatically", isOn: $model.config.autoPost)
                VStack(alignment: .leading) {
                    Slider(value: $model.config.confidenceThreshold, in: 0.5...0.99, step: 0.05) {
                        Text("Post when at least \(Int((model.config.confidenceThreshold * 100).rounded()))% sure")
                    }
                    Text("Anything below this waits for you in the menu bar.").font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!model.config.autoPost)
                Picker("Check for new activity every", selection: $model.config.intervalMinutes) {
                    ForEach([15, 30, 60, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                }
            }
            Section("What counts as working") {
                Stepper("Stop counting after \(Int(model.config.idleSeconds / 60)) min without keyboard or mouse",
                        value: $model.config.idleSeconds, in: 60...900, step: 60)
                Stepper("…or \(Int(model.config.longIdleSeconds / 60)) min in a call or watching a cut",
                        value: $model.config.longIdleSeconds, in: 300...5400, step: 300)
            }
            Section("Undo") {
                HStack {
                    DatePicker("Delete everything TimeTracker posted on", selection: $s.undoDay, displayedComponents: .date)
                    Button("Delete…", role: .destructive) {
                        Task {
                            let n = await model.undo(day: s.undoDay)
                            s.undoResult = "Deleted \(n) entr\(n == 1 ? "y" : "ies")."
                        }
                    }
                }
                if !s.undoResult.isEmpty { Text(s.undoResult).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Test a Day

struct TestDayTab: View {
    @StateObject private var s = TestDayTabLocal()
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Drafts a whole day without posting anything, and checks each entry against what you logged by hand.")
                .foregroundStyle(.secondary)
            HStack {
                DatePicker("Day", selection: $s.day, in: ...Date(), displayedComponents: .date).fixedSize()
                Picker("Model", selection: $s.testModel) { ForEach(models, id: \.0) { Text($0.1).tag($0.0) } }.fixedSize()
                Button(s.running ? "Running…" : "Run test") {
                    Task {
                        s.running = true; s.errorText = nil
                        do { s.result = try await model.testDay(s.day, model: s.testModel) } catch { s.errorText = error.localizedDescription }
                        s.running = false
                    }
                }
                .disabled(s.running)
                if s.running { ProgressView().controlSize(.small) }
            }
            if let errorText = s.errorText { Text(errorText).foregroundStyle(.red).font(.callout) }
            if let r = s.result { TestResultView(result: r) }
            Spacer(minLength: 0)
        }
        .padding()
        .onAppear { s.testModel = model.config.model }
    }
}

struct TestResultView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = TestResultLocal()
    let result: RunResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                if let acc = result.accuracy, acc.total > 0 {
                    Text("Agreed with your timer \(Int((acc.agree / acc.total * 100).rounded()))%").font(.title3.weight(.semibold))
                    Text("of the \(fmtDuration(acc.total * 60)) you logged").foregroundStyle(.secondary)
                } else if result.segments == 0 {
                    Text("No recorded activity for this day.").foregroundStyle(.secondary)
                } else {
                    Text("Nothing logged by hand that day to compare with.").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(result.usage.total.formatted()) tokens").font(.caption).foregroundStyle(.secondary)
            }
            Text("Your own timer isn't always right either. Where TimeTracker picked the wrong task, choose the right one under Correct task. It's saved to your rules so it learns.")
                .font(.caption).foregroundStyle(.secondary)
            if s.saved > 0 {
                Text("\(s.saved) correction\(s.saved == 1 ? "" : "s") added to your rules.").font(.caption).foregroundStyle(.green)
            }
            Table(rows, selection: $s.selected) {
                TableColumn("Time") { r in Text("\(fmtTime(r.row.start))–\(fmtTime(r.row.end))").monospacedDigit() }
                    .width(min: 80, ideal: 90)
                TableColumn("Min") { r in Text("\(Int(r.row.minutes.rounded()))").monospacedDigit() }.width(min: 30, ideal: 34)
                TableColumn("") { r in Text(r.bucket).font(.caption).foregroundStyle(.secondary) }.width(min: 30, ideal: 34)
                TableColumn("Suggested") { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.row.taskName.isEmpty ? r.row.kind : r.row.taskName).lineLimit(1)
                        Text(r.row.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .width(min: 220, ideal: 360)
                TableColumn("Sure") { r in Text("\(Int((r.row.confidence * 100).rounded()))%").monospacedDigit() }.width(min: 36, ideal: 40)
                TableColumn("Your timer") { r in
                    if let m = r.row.matchesActual {
                        Text((m ? "✅ " : "≠ ") + (r.row.actualTaskName ?? "")).lineLimit(2).foregroundStyle(m ? .primary : .secondary)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .width(min: 120, ideal: 200)
                TableColumn("Correct task") { r in correctionPicker(r.row) }
                    .width(min: 140, ideal: 220)
            }
            .frame(minHeight: 220)

            // Everything about the selected row, in full.
            if let id = s.selected, let r = rows.first(where: { $0.id == id })?.row {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(fmtTime(r.start))–\(fmtTime(r.end)) · \(Int(r.minutes.rounded())) min").font(.headline)
                            Spacer()
                            Text("\(Int((r.confidence * 100).rounded()))% sure").foregroundStyle(.secondary)
                        }
                        detail("Suggested", r.taskName.isEmpty ? r.kind : r.taskName + (r.location.isEmpty ? "" : "  ·  " + r.location))
                        detail("What", r.description)
                        detail("Why", r.reason)
                        detail("Apps", r.apps.joined(separator: ", "))
                        if let actual = r.actualTaskName, !actual.isEmpty { detail("Your timer", actual) }
                        HStack {
                            Text("Correct task").foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                            correctionPicker(r)
                            Spacer()
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Select a row to see everything about it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }

    func correctionPicker(_ row: EntryRow) -> some View {
        TaskPicker(selection: Binding(
            get: { s.corrections[row.id] ?? model.catalog?.tasks[row.taskID] },
            set: { task in
                guard let task, task.id != row.taskID else { return }
                s.corrections[row.id] = task
                Rules.addCorrection(row, chosen: task)
                s.saved += 1
            }))
    }

    struct Row: Identifiable { let row: EntryRow; let bucket: String; var id: String { row.id } }

    var rows: [Row] {
        (result.posted.map { Row(row: $0, bucket: "Auto") } + result.review.map { Row(row: $0, bucket: "Ask") }
            + result.personal.map { Row(row: $0, bucket: "Skip") }).sorted { $0.row.start < $1.row.start }
    }
}

final class TestResultLocal: ObservableObject {
    @Published var selected: String? = nil
    @Published var corrections: [String: ClickTask] = [:]
    @Published var saved = 0
}

// MARK: - Accounts

struct AccountsTab: View {
    @StateObject private var s = AccountsTabLocal()
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("ClickUp") {
                HStack {
                    Image(systemName: model.hasClickUpToken ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(model.hasClickUpToken ? .green : .secondary)
                    Text(model.hasClickUpToken ? "Connected" + (model.clickUpUser.map { " as \($0)" } ?? "") : "Not connected")
                }
                SecureField("Personal API token (starts with pk_)", text: $s.clickUpToken)
                HStack {
                    Text("ClickUp › your avatar › Settings › Apps › API Token").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if s.saving { ProgressView().controlSize(.small) }
                    Button("Save") {
                        Task { s.saving = true; await model.saveClickUpToken(s.clickUpToken); s.clickUpToken = ""; s.saving = false }
                    }
                    .disabled(s.clickUpToken.isEmpty || s.saving)
                }
                Button("Reload my task list") { Task { await model.loadCatalog(force: true) } }
                    .disabled(!model.hasClickUpToken)
                if let c = model.catalog {
                    Text("\(c.tasks.count) tasks available to match against.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Claude") {
                if let path = model.claudePath {
                    Label("Claude Code found at \(path)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Label("Claude Code isn't installed on this Mac", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Install it in Terminal with:  curl -fsSL https://claude.ai/install.sh | bash   then run  claude  once to sign in.")
                        .font(.caption).textSelection(.enabled)
                }
                SecureField("Sign-in token for background runs (optional)", text: $s.claudeToken)
                HStack {
                    Text(Keychain.get(Keychain.claudeToken) != nil ? "A token is saved."
                         : "Run  claude setup-token  in Terminal and paste the token here if background runs can't sign in.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button("Save") { Keychain.set(Keychain.claudeToken, s.claudeToken); s.claudeToken = "" }
                        .disabled(s.claudeToken.isEmpty)
                }
                let week = UsageLog.totals(since: Date().timeIntervalSince1970 - 7 * 86400)
                Text("Last 7 days: \(week.runs) runs, \(week.tokens.formatted()) tokens on your Claude plan.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Privacy

struct PrivacyTab: View {
    @StateObject private var s = PrivacyTabLocal()
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Never record these apps") {
                ForEach(model.config.privateBundles, id: \.self) { b in
                    HStack { Text(b); Spacer(); Button("Remove") { model.config.privateBundles.removeAll { $0 == b } } }
                }
                HStack {
                    TextField("App bundle ID, e.g. com.apple.MobileSMS", text: $s.newBundle)
                    Button("Add frontmost app") {
                        if let id = NSWorkspace.shared.runningApplications.first(where: { $0.isActive && $0.bundleIdentifier != Bundle.main.bundleIdentifier })?.bundleIdentifier {
                            s.newBundle = id
                        }
                    }
                    Button("Add") { add(&model.config.privateBundles, &s.newBundle) }.disabled(s.newBundle.isEmpty)
                }
            }
            Section("Never record these websites") {
                ForEach(model.config.privateHosts, id: \.self) { h in
                    HStack { Text(h); Spacer(); Button("Remove") { model.config.privateHosts.removeAll { $0 == h } } }
                }
                HStack {
                    TextField("Domain, e.g. mybank.com", text: $s.newHost)
                    Button("Add") { add(&model.config.privateHosts, &s.newHost) }.disabled(s.newHost.isEmpty)
                }
            }
            Section("Claude Code") {
                Toggle("Note when I prompt Claude Code, and in which project folder", isOn: $model.config.claudeCodePrompts)
                Toggle("Include the first line of each prompt (up to 100 characters)", isOn: $model.config.claudeCodePromptText)
                    .disabled(!model.config.claudeCodePrompts)
                Text("Read from Claude Code's history on this Mac. Only your prompts, never Claude's replies or what it did on its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("Time in these apps and sites isn't recorded and is never sent to Claude. Use Pause in the menu bar for anything else.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func add(_ list: inout [String], _ value: inout String) {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if !v.isEmpty && !list.contains(v) { list.append(v) }
        value = ""
    }
}

// MARK: - Rules

struct RulesTab: View {
    @StateObject private var s = RulesTabLocal()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Plain-English rules Claude follows when it picks a task. Your corrections from review are added at the bottom automatically.")
                .foregroundStyle(.secondary)
            TextEditor(text: $s.text)
                .font(.system(.body, design: .monospaced))
                .onChange(of: s.text) { _ in s.saved = false }
            HStack {
                Text(s.saved ? "Saved to iCloud Drive › TimeTracker › rules.md" : "Unsaved changes")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Revert") { load() }.disabled(s.saved)
                Button("Save") {
                    try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
                    try? s.text.write(to: Paths.rulesFile, atomically: true, encoding: .utf8)
                    s.saved = true
                }
                .keyboardShortcut("s")
                .disabled(s.saved)
            }
        }
        .padding()
        .onAppear(perform: load)
    }

    func load() {
        Rules.ensureExists()
        s.text = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        s.saved = true
    }
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class MatchingTabLocal: ObservableObject {
    @Published var undoDay = Date()
    @Published var undoResult = ""
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class TestDayTabLocal: ObservableObject {
    @Published var day = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    @Published var testModel = "opus"
    @Published var result: RunResult? = nil
    @Published var running = false
    @Published var errorText: String? = nil
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class AccountsTabLocal: ObservableObject {
    @Published var clickUpToken = ""
    @Published var claudeToken = ""
    @Published var saving = false
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class PrivacyTabLocal: ObservableObject {
    @Published var newBundle = ""
    @Published var newHost = ""
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class RulesTabLocal: ObservableObject {
    @Published var text = ""
    @Published var saved = true
}
