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
        .frame(width: 720, height: 520)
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
    @EnvironmentObject var model: AppModel
    @State private var undoDay = Date()
    @State private var undoResult = ""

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
                    DatePicker("Delete everything TimeTracker posted on", selection: $undoDay, displayedComponents: .date)
                    Button("Delete…", role: .destructive) {
                        Task {
                            let n = await model.undo(day: undoDay)
                            undoResult = "Deleted \(n) entr\(n == 1 ? "y" : "ies")."
                        }
                    }
                }
                if !undoResult.isEmpty { Text(undoResult).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Test a Day

struct TestDayTab: View {
    @EnvironmentObject var model: AppModel
    @State private var day = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    @State private var testModel = "opus"
    @State private var result: RunResult?
    @State private var running = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Drafts a whole day without posting anything, and checks each entry against what you logged by hand.")
                .foregroundStyle(.secondary)
            HStack {
                DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date).fixedSize()
                Picker("Model", selection: $testModel) { ForEach(models, id: \.0) { Text($0.1).tag($0.0) } }.fixedSize()
                Button(running ? "Running…" : "Run test") {
                    Task {
                        running = true; error = nil
                        do { result = try await model.testDay(day, model: testModel) } catch { self.error = error.localizedDescription }
                        running = false
                    }
                }
                .disabled(running)
                if running { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            if let r = result { TestResultView(result: r) }
            Spacer(minLength: 0)
        }
        .padding()
        .onAppear { testModel = model.config.model }
    }
}

struct TestResultView: View {
    let result: RunResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                if let acc = result.accuracy, acc.total > 0 {
                    Text("Matched you \(Int((acc.agree / acc.total * 100).rounded()))%").font(.title3.weight(.semibold))
                    Text("\(fmtDuration(acc.agree * 60)) of \(fmtDuration(acc.total * 60)) you logged").foregroundStyle(.secondary)
                } else if result.segments == 0 {
                    Text("No recorded activity for this day.").foregroundStyle(.secondary)
                } else {
                    Text("Nothing logged by hand that day to compare with.").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(result.usage.total.formatted()) tokens").font(.caption).foregroundStyle(.secondary)
            }
            let wrongAuto = result.posted.filter { $0.matchesActual == false }
            if !wrongAuto.isEmpty {
                Text("\(wrongAuto.count) would have been posted to the wrong task (❌ under Auto).")
                    .font(.callout).foregroundStyle(.orange)
            }
            Table(rows) {
                TableColumn("Time") { r in Text("\(fmtTime(r.row.start))–\(fmtTime(r.row.end))").monospacedDigit() }
                    .width(80)
                TableColumn("Min") { r in Text("\(Int(r.row.minutes.rounded()))").monospacedDigit() }.width(32)
                TableColumn("") { r in Text(r.bucket).font(.caption).foregroundStyle(.secondary) }.width(44)
                TableColumn("Suggested") { r in
                    VStack(alignment: .leading) {
                        Text(r.row.taskName.isEmpty ? r.row.kind : r.row.taskName).lineLimit(1)
                        Text(r.row.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                TableColumn("Sure") { r in Text("\(Int((r.row.confidence * 100).rounded()))%").monospacedDigit() }.width(40)
                TableColumn("You logged") { r in
                    if let m = r.row.matchesActual {
                        Text((m ? "✅ " : "❌ ") + (r.row.actualTaskName ?? "")).lineLimit(1)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    struct Row: Identifiable { let row: EntryRow; let bucket: String; var id: String { row.id } }

    var rows: [Row] {
        (result.posted.map { Row(row: $0, bucket: "Auto") } + result.review.map { Row(row: $0, bucket: "Ask") }
            + result.personal.map { Row(row: $0, bucket: "Skip") }).sorted { $0.row.start < $1.row.start }
    }
}

// MARK: - Accounts

struct AccountsTab: View {
    @EnvironmentObject var model: AppModel
    @State private var clickUpToken = ""
    @State private var claudeToken = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section("ClickUp") {
                HStack {
                    Image(systemName: model.hasClickUpToken ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(model.hasClickUpToken ? .green : .secondary)
                    Text(model.hasClickUpToken ? "Connected" + (model.clickUpUser.map { " as \($0)" } ?? "") : "Not connected")
                }
                SecureField("Personal API token (starts with pk_)", text: $clickUpToken)
                HStack {
                    Text("ClickUp › your avatar › Settings › Apps › API Token").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button("Save") {
                        Task { saving = true; await model.saveClickUpToken(clickUpToken); clickUpToken = ""; saving = false }
                    }
                    .disabled(clickUpToken.isEmpty || saving)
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
                SecureField("Sign-in token for background runs (optional)", text: $claudeToken)
                HStack {
                    Text(Keychain.get(Keychain.claudeToken) != nil ? "A token is saved."
                         : "Run  claude setup-token  in Terminal and paste the token here if background runs can't sign in.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button("Save") { Keychain.set(Keychain.claudeToken, claudeToken); claudeToken = "" }
                        .disabled(claudeToken.isEmpty)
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
    @EnvironmentObject var model: AppModel
    @State private var newBundle = ""
    @State private var newHost = ""

    var body: some View {
        Form {
            Section("Never record these apps") {
                ForEach(model.config.privateBundles, id: \.self) { b in
                    HStack { Text(b); Spacer(); Button("Remove") { model.config.privateBundles.removeAll { $0 == b } } }
                }
                HStack {
                    TextField("App bundle ID, e.g. com.apple.MobileSMS", text: $newBundle)
                    Button("Add frontmost app") {
                        if let id = NSWorkspace.shared.runningApplications.first(where: { $0.isActive && $0.bundleIdentifier != Bundle.main.bundleIdentifier })?.bundleIdentifier {
                            newBundle = id
                        }
                    }
                    Button("Add") { add(&model.config.privateBundles, &newBundle) }.disabled(newBundle.isEmpty)
                }
            }
            Section("Never record these websites") {
                ForEach(model.config.privateHosts, id: \.self) { h in
                    HStack { Text(h); Spacer(); Button("Remove") { model.config.privateHosts.removeAll { $0 == h } } }
                }
                HStack {
                    TextField("Domain, e.g. mybank.com", text: $newHost)
                    Button("Add") { add(&model.config.privateHosts, &newHost) }.disabled(newHost.isEmpty)
                }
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
    @State private var text = ""
    @State private var saved = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Plain-English rules Claude follows when it picks a task. Your corrections from review are added at the bottom automatically.")
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .onChange(of: text) { _ in saved = false }
            HStack {
                Text(saved ? "Saved to iCloud Drive › TimeTracker › rules.md" : "Unsaved changes")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Revert") { load() }.disabled(saved)
                Button("Save") {
                    try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
                    try? text.write(to: Paths.rulesFile, atomically: true, encoding: .utf8)
                    saved = true
                }
                .keyboardShortcut("s")
                .disabled(saved)
            }
        }
        .padding()
        .onAppear(perform: load)
    }

    func load() {
        Rules.ensureExists()
        text = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        saved = true
    }
}
