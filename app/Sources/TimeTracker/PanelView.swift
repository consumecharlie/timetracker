import SwiftUI
import TimeTrackerCore

/// What drops down from the menu bar icon.
struct PanelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                Divider()
            }
            nowRow
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.reviewItems.isEmpty { reviewSection; Divider() }
                    entriesSection
                }
            }
            .frame(maxHeight: 420)
            Divider()
            footer
        }
        .frame(width: 400)
        .task { await model.refresh() }
    }

    var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today · \(fmtDuration(model.trackedToday)) tracked").font(.headline)
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.running { ProgressView().controlSize(.small) }
        }
        .padding(14)
    }

    var statusLine: String {
        if let pause = model.pauseLabel { return pause }
        if !model.config.postsToClickUp { return "Recording on \(model.config.machineName)" }
        if let last = model.lastRun { return "Last sync \(last.formatted(date: .omitted, time: .shortened)) · \(model.lastRunSummary)" }
        return "Syncs every \(model.config.intervalMinutes) min"
    }

    var nowRow: some View {
        HStack(spacing: 8) {
            Image(systemName: model.isPaused ? "pause.fill" : "record.circle")
                .foregroundStyle(model.isPaused ? Color.secondary : Color.red)
            if model.isPaused {
                Text("Not recording").foregroundStyle(.secondary)
            } else if let s = model.now, !s.app.isEmpty {
                Text(s.app).fontWeight(.medium)
                Text(s.title.isEmpty ? Activity.shortURL(s.url) : s.title)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                Text("Waiting for activity…").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    var reviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(model.reviewItems.count) need a look", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            ForEach(model.reviewItems) { item in ReviewRow(item: item) }
        }
        .padding(14)
    }

    var entriesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.todayEntries.isEmpty {
                Text(model.hasClickUpToken ? "No time entries yet today." : "Add your ClickUp token in Settings to see today's entries.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.todayEntries) { e in
                HStack(spacing: 8) {
                    Text(fmtTime(e.start)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.taskName).lineLimit(1)
                        if !e.listName.isEmpty { Text(e.listName).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    Text(e.running ? "running" : fmtDuration(e.duration)).monospacedDigit()
                    Text(model.autoEntryIDs.contains(e.id) || e.isAuto ? "auto" : "you")
                        .font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(model.autoEntryIDs.contains(e.id) || e.isAuto ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15),
                                    in: Capsule())
                }
                .font(.callout)
                .contextMenu {
                    if model.autoEntryIDs.contains(e.id) || e.isAuto {
                        Button("Delete this entry", role: .destructive) { Task { await model.deleteEntry(e) } }
                    }
                }
            }
        }
        .padding(14)
    }

    var footer: some View {
        HStack {
            Menu {
                if model.isPaused {
                    Button("Resume recording") { model.resume() }
                } else {
                    Button("For 30 minutes") { model.pause(minutes: 30) }
                    Button("For 1 hour") { model.pause(minutes: 60) }
                    Button("Until tomorrow") { model.pause(minutes: nil) }
                }
            } label: {
                Text(model.isPaused ? "Resume" : "Pause")
            }
            .menuStyle(.borderlessButton).fixedSize()

            Spacer()
            if model.config.postsToClickUp {
                Button("Sync now") { Task { await model.runMatcher() } }.disabled(model.running)
            }
            Button {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            } label: { Image(systemName: "gearshape") }
            .help("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .help("Quit TimeTracker")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// One entry TimeTracker wasn't sure about: accept, pick another task, or dismiss.
struct ReviewRow: View {
    @StateObject private var s = ReviewRowLocal()
    @EnvironmentObject var model: AppModel
    let item: EntryRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(fmtTime(item.start))–\(fmtTime(item.end))").monospacedDigit()
                Text("\(Int(item.minutes.rounded())) min").foregroundStyle(.secondary)
                Spacer()
                Text(item.apps.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.callout)
            Text(item.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                TaskPicker(selection: Binding(
                    get: { s.chosen ?? model.catalog?.tasks[item.taskID] },
                    set: { s.chosen = $0 }))
                Spacer()
                if s.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { s.busy = true; await model.accept(item, task: s.chosen); s.busy = false } } label: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .disabled((s.chosen ?? model.catalog?.tasks[item.taskID]) == nil)
                    .help("Log this time")
                    Button { model.dismiss(item) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .help("Don't log this time")
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A button showing the chosen task; click to search all your tasks.
struct TaskPicker: View {
    @StateObject private var s = TaskPickerLocal()
    @EnvironmentObject var model: AppModel
    @Binding var selection: ClickTask?

    var body: some View {
        Button {
            s.open = true
        } label: {
            HStack(spacing: 4) {
                Text(selection.map { $0.name } ?? "Choose a task…").lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(maxWidth: 220, alignment: .leading)
        }
        .popover(isPresented: $s.open, arrowEdge: .bottom) {
            VStack(spacing: 6) {
                TextField("Search tasks", text: $s.query).textFieldStyle(.roundedBorder)
                List(filtered, id: \.id) { t in
                    Button {
                        selection = t
                        s.open = false
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name)
                            if !t.location.isEmpty { Text(t.location).font(.caption).foregroundStyle(.secondary) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 340, height: 300)
            }
            .padding(8)
        }
    }

    var filtered: [ClickTask] {
        let all = model.catalog?.ranked ?? []
        let words = s.query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return Array(all.prefix(200)) }
        return all.filter { t in
            let hay = (t.name + " " + t.location).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class ReviewRowLocal: ObservableObject {
    @Published var chosen: ClickTask? = nil
    @Published var busy = false
}

/// View-local state (an ObservableObject instead of @State, which needs Xcode's macro plugin).
final class TaskPickerLocal: ObservableObject {
    @Published var open = false
    @Published var query = ""
}
