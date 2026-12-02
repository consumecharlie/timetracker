import SwiftUI
import TimeTrackerCore

/// What drops down from the menu bar icon: today at a glance, anything waiting, and the main controls.
struct PanelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            nowCard
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 12, tint: .orange.opacity(0.15))
            }
            if !model.reviewItems.isEmpty { reviewCard }
            recentCard
            footer
        }
        .padding(14)
        .frame(width: 360)
        .task { await model.refresh() }
    }

    // MARK: header

    var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today").font(.subheadline).foregroundStyle(.secondary)
                Text(fmtDuration(model.trackedToday)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if model.running {
                    ProgressView().controlSize(.small)
                } else if let last = model.lastRun {
                    Text("Synced \(last.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    if !model.lastRunSummary.isEmpty { Text(model.lastRunSummary).font(.caption).foregroundStyle(.secondary) }
                } else if !model.config.postsToClickUp {
                    Text("Recording only").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: now

    var nowCard: some View {
        HStack(spacing: 10) {
            Image(systemName: model.isPaused ? "pause.circle.fill" : "record.circle")
                .font(.title2)
                .foregroundStyle(model.isPaused ? Color.secondary : Color.red)
                .symbolEffect(.pulse, options: .repeating, isActive: !model.isPaused)
            VStack(alignment: .leading, spacing: 1) {
                if model.isPaused {
                    Text(model.pauseLabel ?? "Paused").font(.callout.weight(.medium))
                    Text("Nothing is being recorded").font(.caption).foregroundStyle(.secondary)
                } else if let s = model.now, !s.app.isEmpty {
                    Text(s.app).font(.callout.weight(.medium))
                    Text(s.title.isEmpty ? Activity.shortURL(s.url) : s.title)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Recording").font(.callout.weight(.medium))
                    Text("Waiting for activity…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                if model.isPaused {
                    Button("Resume Recording") { model.resume() }
                } else {
                    Button("Pause for 30 Minutes") { model.pause(minutes: 30) }
                    Button("Pause for 1 Hour") { model.pause(minutes: 60) }
                    Button("Pause Until Tomorrow") { model.pause(minutes: nil) }
                }
            } label: {
                Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .glassButton()
            .fixedSize()
            .help(model.isPaused ? "Resume recording" : "Pause recording")
        }
        .padding(12)
        .glassCard()
    }

    // MARK: review

    var reviewCard: some View {
        Button {
            open(.review)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checklist").font(.title3).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(model.reviewItems.count) entr\(model.reviewItems.count == 1 ? "y needs" : "ies need") a look")
                        .font(.callout.weight(.medium))
                    Text(fmtDuration(model.reviewItems.reduce(0) { $0 + $1.minutes } * 60) + " waiting to be logged")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard(tint: .orange.opacity(0.12))
    }

    // MARK: recent entries

    var recentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.todayEntries.isEmpty {
                Text(model.hasClickUpToken ? "No time logged yet today." : "Connect ClickUp in Settings to see today's entries.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(model.todayEntries.prefix(6)) { e in
                    HStack(spacing: 8) {
                        Text(fmtTime(e.start)).monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(e.taskName).lineLimit(1)
                            if !e.listName.isEmpty { Text(e.listName).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 4)
                        Text(e.running ? "Running" : fmtDuration(e.duration)).monospacedDigit().foregroundStyle(.secondary)
                        if model.autoEntryIDs.contains(e.id) || e.isAuto {
                            Image(systemName: "sparkles").font(.caption).foregroundStyle(.tint).help("Logged by TimeTracker")
                        }
                    }
                    .font(.callout)
                }
                if model.todayEntries.count > 6 {
                    Button("Show all \(model.todayEntries.count) entries") { open(.today) }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
        .padding(12)
        .glassCard()
    }

    // MARK: footer

    var footer: some View {
        GlassGroup {
            HStack(spacing: 8) {
                Button { open(.today) } label: {
                    Label("Open TimeTracker", systemImage: "macwindow").fontWeight(.semibold)
                }
                .glassPillButton(tint: .brandGreen)
                Spacer()
                if model.config.postsToClickUp {
                    Button { Task { await model.runMatcher() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                        .glassButton().disabled(model.running).help("Sync now")
                }
                SettingsLink { Image(systemName: "gearshape") }
                    .glassButton()
                    .help("Settings")
                    .simultaneousGesture(TapGesture().onEnded { NSApp.activate(ignoringOtherApps: true) })
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .glassButton().help("Quit TimeTracker")
            }
        }
    }

    func open(_ section: AppSection) {
        model.section = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
