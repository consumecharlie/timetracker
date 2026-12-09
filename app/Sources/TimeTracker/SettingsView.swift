import SwiftUI
import TimeTrackerCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            MatchingTab().tabItem { Label("Matching", systemImage: "sparkles") }
            AccountsTab().tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            PrivacyTab().tabItem { Label("Privacy", systemImage: "hand.raised") }
        }
        .frame(width: 620)
        .frame(minHeight: 460)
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
            Section("Jump Desktop") {
                Toggle("Read what's in front on Macs I control through Jump Desktop", isOn: $model.config.readJumpDesktop)
                HStack {
                    Image(systemName: RemoteScreen.hasPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(RemoteScreen.hasPermission ? .green : .orange)
                    Text(RemoteScreen.hasPermission ? "Screen Recording is on." : "Needs Screen Recording permission.")
                    Spacer()
                    if !RemoteScreen.hasPermission {
                        Button("Allow…") {
                            RemoteScreen.requestPermission()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                    }
                }
                Text("Only while a Jump Desktop window is in front: a snapshot of just that window is read on this Mac and thrown away. Only the remote app's name and the window titles at the top of its screen are kept.")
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
            Section("Timer") {
                LabeledContent("Placeholder task", value: model.catalog?.tasks[model.config.placeholderTaskID]?.name ?? model.config.placeholderTaskID)
                Text("While the timer runs, ClickUp's timer runs on this task. When you stop, the time is sorted onto the right tasks and this entry is replaced.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Ask if I've been away \(Int(model.config.timerNudgeMinutes)) min with the timer running",
                        value: $model.config.timerNudgeMinutes, in: 5...60, step: 5)
                Stepper("Stop a forgotten timer after \(Int(model.config.forgottenTimerMinutes / 60)) h away",
                        value: $model.config.forgottenTimerMinutes, in: 60...480, step: 60)
                Stepper("Suggest starting the timer after \(Int(model.config.untrackedNudgeMinutes)) min of work",
                        value: $model.config.untrackedNudgeMinutes, in: 5...60, step: 5)
                Stepper("Daily goal: \(model.config.dailyGoalHours.formatted()) h",
                        value: $model.config.dailyGoalHours, in: 1...12, step: 0.5)
                Toggle("This Mac handles timers stopped elsewhere", isOn: $model.config.postsToClickUp)
                Text("Turn this on for one Mac only: the one that's on most of the day. It sorts blocks stopped in ClickUp or on your phone, and stops forgotten timers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Claude") {
                Picker("Model", selection: $model.config.model) {
                    ForEach(models, id: \.0) { Text($0.1).tag($0.0) }
                }
                Text("Runs through Claude Code on your Claude plan. Use Test a Day to compare models on a real day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("End-of-day review") {
                VStack(alignment: .leading) {
                    Slider(value: $model.config.reviewBelowConfidence, in: 0.5...0.99, step: 0.05) {
                        Text("Flag entries less than \(Int((model.config.reviewBelowConfidence * 100).rounded()))% sure")
                    }
                    Text("Every entry is posted when you stop the timer. Flagged ones wait in Review so you can check them at the end of the day.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Entries") {
                Picker("Start a new entry", selection: $model.config.splitByApp) {
                    Text("Whenever I switch apps or what I'm on in them").tag(true)
                    Text("When Claude sees the activity change").tag(false)
                }
                if model.config.splitByApp {
                    Stepper("Ignore switches shorter than \(Int(model.config.appSwitchMinSeconds / 60)) min",
                            value: $model.config.appSwitchMinSeconds, in: 60...600, step: 60)
                    Text("A different app, Claude conversation, browser page or Slack channel starts a new stretch. Quick looks stay in the entry around them, and back-to-back stretches on the same task are posted as one entry.")
                        .font(.caption).foregroundStyle(.secondary)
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
            Section("Granola") {
                HStack {
                    Image(systemName: Keychain.get(Granola.keychainService) != nil ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Keychain.get(Granola.keychainService) != nil ? .green : .secondary)
                    Text(Keychain.get(Granola.keychainService) != nil ? "Personal API key saved" : "Not connected")
                    Spacer()
                    Button("Test") {
                        Task {
                            guard let key = Keychain.get(Granola.keychainService) else { return }
                            do {
                                let r = try await Granola.testConnection(key: key)
                                s.granolaResult = "Connected: \(r.count) meetings in the last week."
                            } catch { s.granolaResult = "Didn't work: \(error.localizedDescription)" }
                        }
                    }
                    .disabled(Keychain.get(Granola.keychainService) == nil)
                }
                SecureField("Personal API key (starts with grn_)", text: $s.granolaKey)
                HStack {
                    Text("Granola › Settings › API › Personal API keys. Used to name meetings and get their exact times.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save") { Keychain.set(Granola.keychainService, s.granolaKey); s.granolaKey = ""; s.granolaResult = "" }
                        .disabled(s.granolaKey.isEmpty)
                }
                if !s.granolaResult.isEmpty { Text(s.granolaResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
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


/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class MatchingTabLocal: ObservableObject {
    @Published var undoDay = Date()
    @Published var undoResult = ""
}


/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class AccountsTabLocal: ObservableObject {
    @Published var granolaKey = ""
    @Published var granolaResult = ""
    @Published var clickUpToken = ""
    @Published var claudeToken = ""
    @Published var saving = false
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class PrivacyTabLocal: ObservableObject {
    @Published var newBundle = ""
    @Published var newHost = ""
}

