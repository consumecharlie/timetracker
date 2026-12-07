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
    public var listID = ""
    public var statusColor = ""
    public var statusType = ""

    public init(id: String, name: String, list: String = "", folder: String = "", space: String = "",
                uses: Int = 0, seconds: Double = 0, billable: Bool? = nil, assigned: Bool = false, status: String = "",
                listID: String = "") {
        self.id = id; self.name = name; self.list = list; self.folder = folder; self.space = space
        self.uses = uses; self.seconds = seconds; self.billable = billable; self.assigned = assigned; self.status = status
        self.listID = listID
    }

    enum CodingKeys: String, CodingKey { case id, name, list, folder, space, uses, seconds, billable, assigned, status, listID, statusColor, statusType }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        list = (try? c.decode(String.self, forKey: .list)) ?? ""
        folder = (try? c.decode(String.self, forKey: .folder)) ?? ""
        space = (try? c.decode(String.self, forKey: .space)) ?? ""
        uses = (try? c.decode(Int.self, forKey: .uses)) ?? 0
        seconds = (try? c.decode(Double.self, forKey: .seconds)) ?? 0
        billable = try? c.decode(Bool.self, forKey: .billable)
        assigned = (try? c.decode(Bool.self, forKey: .assigned)) ?? false
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        listID = (try? c.decode(String.self, forKey: .listID)) ?? ""
        statusColor = (try? c.decode(String.self, forKey: .statusColor)) ?? ""
        statusType = (try? c.decode(String.self, forKey: .statusType)) ?? ""
    }

    /// Fill status name, colour and type from a ClickUp task's "status" object.
    mutating func setStatus(_ raw: Any?) {
        guard let st = raw as? [String: Any] else { return }
        status = st["status"] as? String ?? status
        statusColor = st["color"] as? String ?? statusColor
        statusType = st["type"] as? String ?? statusType
    }

    public var location: String {
        [space, folder, list].filter { !$0.isEmpty && $0 != "hidden" }.joined(separator: " › ")
    }
}

public struct Catalog: Codable {
    public var builtDay: String
    public var builtAt: Double? = nil
    public var tasks: [String: ClickTask]

    public init(builtDay: String, tasks: [String: ClickTask], builtAt: Double? = nil) {
        self.builtDay = builtDay
        self.tasks = tasks
        self.builtAt = builtAt
    }

    /// Rebuilt every few hours so tasks created or first used today show up.
    public var isStale: Bool {
        guard let builtAt else { return true }
        // Lists saved before status colours were recorded get refreshed once.
        if !tasks.isEmpty && !tasks.values.contains(where: { !$0.statusColor.isEmpty }) { return true }
        return Date().timeIntervalSince1970 - builtAt > 3 * 3600
    }

    /// Every task you've logged time to recently, every open task assigned to you, and every task in the
    /// project lists you've worked in over the last two weeks (so sibling tasks like "Pre-Production Review"
    /// are there even if you've never logged to them). Billable comes from your latest entry on the task,
    /// else from the rest of its list.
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
        var lists: [String: (list: String, folder: String, space: String, lastUsed: Double)] = [:]
        let sorted = raw.sorted { Double("\($0["start"] ?? 0)") ?? 0 < Double("\($1["start"] ?? 0)") ?? 0 }
        for e in sorted {
            guard let t = e["task"] as? [String: Any], let id = t["id"] as? String else { continue }
            let loc = e["task_location"] as? [String: Any] ?? [:]
            let listID = loc["list_id"].map { "\($0)" } ?? ""
            var rec = tasks[id] ?? ClickTask(
                id: id, name: t["name"] as? String ?? "", list: loc["list_name"] as? String ?? "",
                folder: loc["folder_name"] as? String ?? "", space: loc["space_name"] as? String ?? "",
                status: (t["status"] as? [String: Any])?["status"] as? String ?? "", listID: listID)
            if !listID.isEmpty {
                let started = (Double("\(e["start"] ?? 0)") ?? 0) / 1000
                lists[listID] = (rec.list, rec.folder, rec.space, max(started, lists[listID]?.lastUsed ?? 0))
            }
            let billable = e["billable"] as? Bool ?? false
            rec.setStatus(t["status"])
            rec.uses += 1
            rec.seconds += max(0, (Double("\(e["duration"] ?? 0)") ?? 0) / 1000)
            rec.billable = billable
            tasks[id] = rec
            listVotes[rec.list, default: [:]][billable, default: 0] += 1
        }

        let me = try await cu.user()
        for t in try await cu.assignedOpenTasks(userID: me.id) {
            guard let id = t["id"] as? String else { continue }
            let list = t["list"] as? [String: Any] ?? [:]
            let listID = list["id"].map { "\($0)" } ?? ""
            if tasks[id] == nil {
                tasks[id] = ClickTask(
                    id: id, name: t["name"] as? String ?? "",
                    list: list["name"] as? String ?? "",
                    folder: (t["folder"] as? [String: Any])?["name"] as? String ?? "",
                    status: (t["status"] as? [String: Any])?["status"] as? String ?? "", listID: listID)
            }
            tasks[id]?.assigned = true
            tasks[id]?.setStatus(t["status"])
            if !listID.isEmpty && lists[listID] == nil, let rec = tasks[id] {
                lists[listID] = (rec.list, rec.folder, rec.space, now)
            }
        }

        // Sibling tasks in the lists you've worked in over the last two weeks.
        let recent = lists.filter { now - $0.value.lastUsed < 14 * 86400 }
        for (listID, where_) in recent {
            guard let listTasks = try? await cu.listTasks(listID) else { continue }
            for t in listTasks {
                guard let id = t["id"] as? String else { continue }
                if tasks[id] == nil {
                    tasks[id] = ClickTask(id: id, name: t["name"] as? String ?? "", list: where_.list, folder: where_.folder,
                                          space: where_.space, listID: listID)
                }
                tasks[id]?.setStatus(t["status"])  // current status, fresher than the one on old entries
            }
        }
        for (id, t) in tasks where t.billable == nil {
            let votes = listVotes[t.list] ?? [:]
            tasks[id]?.billable = votes.isEmpty ? defaultBillable : (votes[true, default: 0] >= votes[false, default: 0])
        }
        return Catalog(builtDay: Date.dayString(Date()), tasks: tasks, builtAt: now)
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

    /// Forgiving search for the task picker: hyphens and case don't matter, abbreviations like "NGTL"
    /// match "NextGen TL", and tasks matching more of your words come first (not only exact matches).
    public func search(_ query: String) -> [ClickTask] {
        let words = Self.words(query)
        guard !words.isEmpty else { return Array(ranked.prefix(200)) }
        var scored: [(ClickTask, Int)] = []
        for t in tasks.values {
            let nameWords = Self.words(t.name)
            let placeWords = Self.words([t.space, t.folder, t.list].joined(separator: " "))
            let hay = (nameWords + placeWords).joined(separator: " ")
            let acronyms = Self.acronyms([t.space, t.folder, t.list, t.name])
            var score = 0
            for w in words {
                if nameWords.contains(where: { $0.hasPrefix(w) }) { score += 3 }
                else if hay.contains(w) || acronyms.contains(where: { $0.hasPrefix(w) }) { score += 2 }
            }
            if score > 0 { scored.append((t, score)) }
        }
        return scored.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : ($0.0.seconds != $1.0.seconds ? $0.0.seconds > $1.0.seconds : $0.0.name < $1.0.name)
        }.prefix(200).map(\.0)
    }

    /// Lowercase words with punctuation removed; "Pre-Production" -> ["preproduction", "pre", "production"].
    static func words(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.lowercased().split(whereSeparator: { $0.isWhitespace || "/|›:,()[]".contains($0) }) {
            let parts = raw.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if parts.isEmpty { continue }
            out.append(parts.joined())
            if parts.count > 1 { out += parts }
        }
        return out
    }

    /// Initials of each phrase, splitting CamelCase too: "CallRail NextGen TL" -> "crngtl", "ngtl", ...
    static func acronyms(_ phrases: [String]) -> [String] {
        var out: [String] = []
        for phrase in phrases where !phrase.isEmpty {
            var initials: [Character] = []
            for word in phrase.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                var prevLower = false
                for (i, ch) in word.enumerated() {
                    if i == 0 || (ch.isUppercase && prevLower) { initials.append(Character(ch.lowercased())) }
                    else if ch.isUppercase && i > 0 && word.allSatisfy({ $0.isUppercase }) { initials.append(Character(ch.lowercased())) }
                    prevLower = ch.isLowercase
                }
            }
            // every run of consecutive initials, so "NGTL" matches inside "CallRail NextGen TL"
            let s = String(initials)
            for start in s.indices { out.append(String(s[start...])) }
        }
        return out
    }

    /// Tasks for the picker: most-used first.
    public var ranked: [ClickTask] {
        tasks.values.sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }
}
