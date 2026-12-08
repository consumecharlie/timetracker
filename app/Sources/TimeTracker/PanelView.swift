import SwiftUI
import TimeTrackerCore

/// What drops down from the menu bar: the timer (start / stop, like ClickUp's), what the last block
/// was sorted into, today's total and anything to check, and the main controls.
struct PanelView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            timerCard
            if let notice = model.timerNotice { notice_(notice) }
            if let error = model.lastError { notice_(error, color: .orange) }
            if model.sorting { sortingCard } else if let sort = model.lastSort { receiptCard(sort) }
            todayCard
            footer
        }
        .padding(14)
        .frame(width: 360)
        .task { await model.refresh(); await model.pollTimer() }
    }

    // MARK: timer

    var timerCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                if let t = model.timer {
                    Text(model.timerElapsed)
                        .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(model.timerOnPlaceholder ? "Sorted onto your tasks when you stop" : "On \(t.taskName)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("0:00:00")
                        .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(model.isPaused ? (model.pauseLabel ?? "Recording paused") : "Start the timer when you start working")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                Task { if model.timer == nil { await model.startTimer() } else { await model.stopTimer() } }
            } label: {
                Image(systemName: model.timer == nil ? "play.fill" : "stop.fill")
                    .font(.title2)
                    .frame(width: 30, height: 30)
            }
            .buttonBorderShape(.circle)
            .modifier(TimerButtonStyle(running: model.timer != nil))
            .disabled(model.timerBusy || !model.hasClickUpToken)
            .keyboardShortcut(.space, modifiers: [])
            .help(model.timer == nil ? "Start timer" : "Stop timer and sort the time onto your tasks")
        }
        .padding(14)
        .glassCard()
    }

    // MARK: last block

    var sortingCard: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Sorting your time onto tasks…").font(.callout)
            Spacer()
        }
        .padding(12)
        .glassCard()
    }

    func receiptCard(_ sort: SortResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last block · \(fmtDay(sort.start)), \(fmtClockRange(sort.start, sort.end))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(fmtDuration(sort.postedMinutes * 60)).font(.caption.weight(.semibold)).monospacedDigit()
            }
            if sort.keptPlaceholder {
                Text("No activity was recorded, so the time stayed on the placeholder task.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if sort.posted.isEmpty {
                Text(sort.end - sort.start < 60 ? "Under a minute, so nothing was logged."
                                                : "Nothing in this block needed an entry (only short or personal activity).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(sort.posted.prefix(6)) { row in
                HStack(spacing: 8) {
                    Image(systemName: row.flagged == true ? "questionmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(row.flagged == true ? Color.orange : Color.green)
                    Text(row.taskName.isEmpty ? "Unsorted" : row.taskName).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(fmtDuration(row.end - row.start)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            if sort.posted.count > 6 {
                Text("+ \(sort.posted.count - 6) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .glassCard()
    }

    // MARK: today

    var todayCard: some View {
        Button { open(model.reviewItems.isEmpty ? .today : .review) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Today").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            // Includes the running timer, like ClickUp's total.
                            Text(fmtDuration(model.trackedToday))
                                .font(.title3.weight(.semibold)).monospacedDigit()
                            Text("/ \(fmtGoal(model.config.dailyGoalHours))").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !model.reviewItems.isEmpty {
                        Label("\(model.reviewItems.count) to check", systemImage: "questionmark.circle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                ProgressView(value: min(model.trackedToday / max(1, model.config.dailyGoalHours * 3600), 1))
                    .progressViewStyle(.linear)
                    .tint(.brandGreen)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard()
    }

    func fmtGoal(_ hours: Double) -> String {
        hours == hours.rounded() ? "\(Int(hours))h" : fmtDuration(hours * 3600)
    }

    // MARK: footer

    var footer: some View {
        GlassGroup {
            HStack(spacing: 8) {
                Button { open(model.reviewItems.isEmpty ? .today : .review) } label: {
                    Label("Open TimeTracker", systemImage: "macwindow")
                }
                .brandGlassButton()
                Spacer()
                Menu {
                    if model.isPaused {
                        Button("Resume Recording") { model.resume() }
                    } else {
                        Button("Pause Recording for 30 Minutes") { model.pause(minutes: 30) }
                        Button("Pause Recording for 1 Hour") { model.pause(minutes: 60) }
                        Button("Pause Recording Until Tomorrow") { model.pause(minutes: nil) }
                    }
                    Divider()
                    Button("Quit TimeTracker") { NSApp.terminate(nil) }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).menuIndicator(.hidden).glassButton().fixedSize()
                SettingsLink { Image(systemName: "gearshape") }
                    .glassButton()
                    .help("Settings")
                    .simultaneousGesture(TapGesture().onEnded { NSApp.activate(ignoringOtherApps: true) })
            }
        }
    }

    func notice_(_ text: String, color: Color = .secondary) -> some View {
        Label(text, systemImage: color == .orange ? "exclamationmark.triangle.fill" : "info.circle.fill")
            .font(.caption).foregroundStyle(color)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .help(text)
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 12)
    }

    func open(_ section: AppSection) {
        model.section = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Green play / red stop, as native prominent glass buttons.
struct TimerButtonStyle: ViewModifier {
    let running: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.buttonStyle(.glassProminent).tint(running ? .red : .brandGreen).controlSize(.large)
        } else {
            content.buttonStyle(.borderedProminent).tint(running ? .red : .brandGreen).controlSize(.large)
        }
    }
}
