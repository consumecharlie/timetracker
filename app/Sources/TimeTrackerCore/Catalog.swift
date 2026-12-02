import Foundation

/// A ClickUp task your time can go to.
public struct ClickTask: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var list = ""
    public var folder = ""
    public var space = ""
    public var uses = 0
    public var seconds: Double = 0
    public var billable: Bool? = nil
    public var assigned = false
    public var status = ""

    public init(id: String, name: String, list: String = "", folder: String = "", space: String = "",
                uses: Int = 0, seconds: Double = 0, billable: Bool? = nil, assigned: Bool = false, status: String = "") {
        self.id = id; self.name = name; self.list = list; self.folder = folder; self.space = space
        self.uses = uses; self.seconds = seconds; self.billable = billable; self.assigned = assigned; self.status = status
    }

    public var location: String {
        [space, folder, list].filter { !$0.isEmpty && $0 != "hidden" }.joined(separator: " › ")
    }
}

public struct Catalog: Codable {
    public var builtDay: String
    public var tasks: [String: ClickTask]

    public init(builtDay: String, tasks: [String: ClickTask]) {
        self.builtDay = builtDay
        self.tasks = tasks
    }

    /// Every task you've logged time to recently, plus every open task assigned to you.
    /// Billable comes from your latest entry on the task, else from the rest of its list.
    public static func build(_ cu: ClickUp, lookbackDays: Int, defaultBillable: Bool) async throws -> Catalog {
        let now = Date().timeIntervalSince1970
        let team = try await cu.resolveTeamID()
        let raw = try await cu.request("GET", "team/\(team)/time_entries", query: [
            URLQueryItem(name: "start_date", value: String(Int((now - Double(lookbackDays) * 86400) * 1000))),
            URLQueryItem(name: "end_date", value: String(Int(now * 1000))),
            URLQueryItem(name: "include_location_names", value: "true"),
        ])["data"] as? [[String: Any]] ?? []

        var tasks: [String: ClickTask] = [:]
        var listVotes: [String: [Bool: Int]] = [:]
        let sorted = raw.sorted { Double("\($0["start"] ?? 0)") ?? 0 < Double("\($1["start"] ?? 0)") ?? 0 }
        for e in sorted {
            guard let t = e["task"] as? [String: Any], let id = t["id"] as? String else { continue }
            let loc = e["task_location"] as? [String: Any] ?? [:]
            var rec = tasks[id] ?? ClickTask(
                id: id, name: t["name"] as? String ?? "", list: loc["list_name"] as? String ?? "",
                folder: loc["folder_name"] as? String ?? "", space: loc["space_name"] as? String ?? "",
                status: (t["status"] as? [String: Any])?["status"] as? String ?? "")
            let billable = e["billable"] as? Bool ?? false
            rec.uses += 1
            rec.seconds += max(0, (Double("\(e["duration"] ?? 0)") ?? 0) / 1000)
            rec.billable = billable
            tasks[id] = rec
            listVotes[rec.list, default: [:]][billable, default: 0] += 1
        }

        let me = try await cu.user()
        for t in try await cu.assignedOpenTasks(userID: me.id) {
            guard let id = t["id"] as? String else { continue }
            if tasks[id] == nil {
                tasks[id] = ClickTask(
                    id: id, name: t["name"] as? String ?? "",
                    list: (t["list"] as? [String: Any])?["name"] as? String ?? "",
                    folder: (t["folder"] as? [String: Any])?["name"] as? String ?? "",
                    status: (t["status"] as? [String: Any])?["status"] as? String ?? "")
            }
            tasks[id]?.assigned = true
        }
        for (id, t) in tasks where t.billable == nil {
            let votes = listVotes[t.list] ?? [:]
            tasks[id]?.billable = votes.isEmpty ? defaultBillable : (votes[true, default: 0] >= votes[false, default: 0])
        }
        return Catalog(builtDay: Date.dayString(Date()), tasks: tasks)
    }

    /// The task list Claude reads, grouped by location, most-used first.
    public func describe() -> String {
        let groups = Dictionary(grouping: tasks.values) { $0.location.isEmpty ? "(no location)" : $0.location }
        let ordered = groups.sorted {
            let a = $0.value.reduce(0) { $0 + $1.seconds }, b = $1.value.reduce(0) { $0 + $1.seconds }
            return a != b ? a > b : $0.key < $1.key
        }
        var lines: [String] = []
        for (where_, items) in ordered {
            lines.append("## \(where_)")
            for t in items.sorted(by: { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }) {
                var bits: [String] = []
                if t.uses > 0 { bits.append("logged \(t.uses)x, \(String(format: "%.1f", t.seconds / 3600))h in last 30d") }
                if t.assigned { bits.append("assigned to you") }
                if !t.status.isEmpty { bits.append("status: \(t.status)") }
                lines.append("- \(t.id) :: \(t.name)" + (bits.isEmpty ? "" : "  (\(bits.joined(separator: "; ")))"))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Tasks for the picker: most-used first.
    public var ranked: [ClickTask] {
        tasks.values.sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }
}
