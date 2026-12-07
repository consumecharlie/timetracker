import SwiftUI
import TimeTrackerCore

extension Color {
    /// Consume Media's primary green, from the app icon.
    static let brandGreen = Color(red: 0x6A / 255, green: 0xC3 / 255, blue: 0x87 / 255)
}

// MARK: - Liquid Glass, with a material fallback before macOS 26

extension View {
    /// A glass capsule (badges, status pills).
    @ViewBuilder func glassCapsule(tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular.tint(tint), in: .capsule)
        } else {
            self.background((tint ?? .clear).opacity(0.25), in: Capsule()).background(.thinMaterial, in: Capsule())
        }
    }

    /// A glass card (grouped content in the menu bar panel).
    @ViewBuilder func glassCard(cornerRadius: CGFloat = 14, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder func glassButton() -> some View {
        if #available(macOS 26, *) { self.buttonStyle(.glass) } else { self.buttonStyle(.bordered) }
    }

    /// Apple's own prominent Liquid Glass button: pill-shaped, tinted with the brand green.
    @ViewBuilder func brandGlassButton() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(.brandGreen).controlSize(.large)
        } else {
            self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.brandGreen).controlSize(.large)
        }
    }

    @ViewBuilder func glassProminentButton() -> some View {
        if #available(macOS 26, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent) }
    }
}

extension Color {
    /// The dark ink from the app icon's outlines.
    static let brandInk = Color(red: 0x15 / 255, green: 0x19 / 255, blue: 0x19 / 255)
}

/// Groups glass shapes so they blend and morph together on macOS 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Small pieces

/// "auto" / "you" / "review" style pill.
struct Pill: View {
    let text: String
    var tint: Color? = nil
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .glassCapsule(tint: tint)
    }
}

extension Color {
    /// "#6AC387" or "6ac387"
    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// ClickUp-style status marker next to a task name: a ring in the status colour, or a check when done.
struct StatusMark: View {
    let name: String
    let color: String
    let type: String

    var body: some View {
        let done = type == "closed" || type == "done"
        let tint = Color(hex: color) ?? (done ? .green : .secondary)
        Image(systemName: done ? "checkmark.circle.fill" : "circle.inset.filled")
            .foregroundStyle(tint)
            .font(.body)
            .help(name.isEmpty ? "Status unknown" : name.capitalized)
            .opacity(color.isEmpty && type.isEmpty ? 0 : 1)
    }
}

/// The red trash button at the end of a row.
struct DeleteButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "trash").foregroundStyle(.red) }
            .buttonStyle(.plain)
            .help("Delete")
    }
}

/// Asks before anything is removed from ClickUp.
struct DeleteConfirmation: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.alert(model.pendingDelete?.title ?? "", isPresented: Binding(
            get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let p = model.pendingDelete { Task { await p.action() } }
                model.pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
        } message: { Text(model.pendingDelete?.detail ?? "") }
    }
}

extension View {
    func deleteConfirmation() -> some View { modifier(DeleteConfirmation()) }
}

/// ClickUp-style billable mark: a green $ when billable, greyed out when not. Click to switch.
struct BillableToggle: View {
    let billable: Bool?
    var action: (() -> Void)? = nil

    var body: some View {
        let icon = Image(systemName: "dollarsign.circle.fill")
            .font(.title3)
            .foregroundStyle(billable == true ? Color.brandGreen : Color.secondary.opacity(0.35))
            .help(billable == nil ? "Billable unknown" : billable! ? "Billable (click to make non-billable)" : "Not billable (click to make billable)")
        if let action {
            Button(action: action) { icon }.buttonStyle(.plain)
        } else {
            icon
        }
    }
}

/// Confidence as a small colored meter.
struct ConfidenceBadge: View {
    let value: Double
    var color: Color { value >= 0.8 ? .green : value >= 0.5 ? .orange : .red }
    var body: some View {
        HStack(spacing: 4) {
            Gauge(value: value) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(color)
                .scaleEffect(0.45)
                .frame(width: 18, height: 18)
            Text("\(Int((value * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// A label/value line in an inspector.
struct InspectorRow: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "4:41 pm - 4:44 pm EST"
func timeRange(_ start: Double, _ end: Double) -> String { fmtClockRange(start, end) }

// MARK: - Task choosing

/// A searchable list of your ClickUp tasks, used inside inspectors and popovers.
struct TaskSearchList: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var s = TaskSearchLocal()
    var selectedID: String?
    var onPick: (ClickTask) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search tasks, projects, clients", text: $s.query).textFieldStyle(.plain)
                if !s.query.isEmpty {
                    Button { s.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .glassCapsule()

            List(results, id: \.id) { t in
                Button { onPick(t) } label: {
                    HStack {
                        StatusMark(name: t.status, color: t.statusColor, type: t.statusType)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name).lineLimit(1)
                            if !t.location.isEmpty {
                                Text(t.location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        if t.id == selectedID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // Scroll inside the space given; never ask for the height of every task.
            .frame(minHeight: 120, idealHeight: 280, maxHeight: .infinity)
            .overlay {
                if model.catalog == nil && model.catalogLoading {
                    ProgressView("Loading your tasks…")
                } else if model.catalog == nil {
                    ContentUnavailableView("No task list yet", systemImage: "list.bullet",
                                           description: Text(model.hasClickUpToken ? "Use Settings › Accounts › Reload my task list."
                                                             : "Add your ClickUp token in Settings › Accounts."))
                } else if results.isEmpty {
                    ContentUnavailableView("No matching tasks", systemImage: "magnifyingglass",
                                           description: Text("Try fewer words."))
                }
            }
        }
    }

    var results: [ClickTask] { model.catalog?.search(s.query) ?? [] }
}

final class TaskSearchLocal: ObservableObject {
    @Published var query = ""
}

/// A button showing the chosen task that opens the searchable list in a popover.
struct TaskPicker: View {
    @EnvironmentObject var model: AppModel
    @Binding var selection: ClickTask?
    @StateObject private var s = TaskPickerLocal()

    var body: some View {
        Button {
            s.open = true
        } label: {
            HStack(spacing: 4) {
                Text(selection?.name ?? "Choose a task…").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
        }
        .glassButton()
        .popover(isPresented: $s.open, arrowEdge: .bottom) {
            TaskSearchList(selectedID: selection?.id) { t in
                selection = t
                s.open = false
            }
            .environmentObject(model)
            .frame(width: 460, height: 380)
            .padding(10)
        }
    }
}

final class TaskPickerLocal: ObservableObject {
    @Published var open = false
}
