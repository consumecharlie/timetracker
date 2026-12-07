import Foundation

public struct ClickUpError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct TimeEntry: Identifiable, Equatable {
    public var id: String
    public var taskID: String
    public var taskName: String
    public var listName: String
    public var start: Double
    public var end: Double          // now, for a running timer
    public var billable: Bool
    public var running: Bool
    public var tags: [String]
    public var description: String
    /// The task's status, as ClickUp shows it next to the name: its colour, and whether it counts as done.
    public var statusName = ""
    public var statusColor = ""
    public var statusType = ""

    public var duration: Double { end - start }
    public var isAuto: Bool { tags.contains("auto") }

    init(_ d: [String: Any], now: Double) {
        func num(_ v: Any?) -> Double {
            if let s = v as? String { return Double(s) ?? 0 }
            return (v as? NSNumber)?.doubleValue ?? 0
        }
        let task = d["task"] as? [String: Any] ?? [:]
        let loc = d["task_location"] as? [String: Any] ?? [:]
        id = "\(d["id"] ?? "")"
        taskID = task["id"] as? String ?? ""
        taskName = task["name"] as? String ?? "(no task)"
        listName = loc["list_name"] as? String ?? ""
        start = num(d["start"]) / 1000
        let dur = num(d["duration"])
        running = dur < 0 || d["end"] == nil || d["end"] is NSNull
        end = running ? now : num(d["end"]) / 1000
        billable = d["billable"] as? Bool ?? false
        tags = (d["tags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        description = d["description"] as? String ?? ""
        let status = task["status"] as? [String: Any] ?? [:]
        statusName = status["status"] as? String ?? ""
        statusColor = status["color"] as? String ?? ""
        statusType = status["type"] as? String ?? ""
    }

    public init(id: String, taskID: String, taskName: String, listName: String = "", start: Double, end: Double,
                billable: Bool = true, tags: [String] = [], description: String = "") {
        self.id = id; self.taskID = taskID; self.taskName = taskName; self.listName = listName
        self.start = start; self.end = end; self.billable = billable; self.running = false
        self.tags = tags; self.description = description
    }
}

/// The ClickUp API v2 calls TimeTracker needs.
public protocol ClickUpAPI {
    func timeEntries(start: Double, end: Double) async throws -> [TimeEntry]
    func createTimeEntry(taskID: String, start: Double, duration: Double, description: String,
                         billable: Bool, tag: String?) async throws -> String
    func deleteTimeEntry(_ id: String) async throws
    func updateTimeEntry(_ id: String, taskID: String, billable: Bool) async throws
}

public final class ClickUp: ClickUpAPI {
    let token: String
    public private(set) var teamID: String
    let base = URL(string: "https://api.clickup.com/api/v2")!

    public init(token: String, teamID: String = "") {
        self.token = token
        self.teamID = teamID
    }

    @discardableResult
    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!, timeoutInterval: 60)
        req.httpMethod = method
        req.setValue(token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }

        var lastError: Error = ClickUpError(message: "\(method) \(path) failed")
        for attempt in 0..<5 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 || status >= 500 {
                    let reset = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)
                    let wait = reset.map { max(1, $0 - Date().timeIntervalSince1970) } ?? pow(2, Double(attempt))
                    try await Task.sleep(nanoseconds: UInt64(min(wait, 60) * 1_000_000_000))
                    continue
                }
                guard (200..<300).contains(status) else {
                    let text = String(data: data, encoding: .utf8) ?? ""
                    throw ClickUpError(message: "ClickUp \(method) \(path) → \(status): \(text.prefix(300))")
                }
                if data.isEmpty { return [:] }
                return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            } catch let e as ClickUpError {
                throw e
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt)) * 1_000_000_000))
            }
        }
        throw lastError
    }

    public func user() async throws -> (id: Int, name: String) {
        let u = try await request("GET", "user")["user"] as? [String: Any] ?? [:]
        return ((u["id"] as? NSNumber)?.intValue ?? 0, u["username"] as? String ?? "")
    }

    public func resolveTeamID() async throws -> String {
        if !teamID.isEmpty { return teamID }
        let teams = try await request("GET", "team")["teams"] as? [[String: Any]] ?? []
        guard teams.count == 1, let id = teams.first?["id"] else {
            throw ClickUpError(message: "Expected one ClickUp workspace, found \(teams.count).")
        }
        teamID = "\(id)"
        return teamID
    }

    public func timeEntries(start: Double, end: Double) async throws -> [TimeEntry] {
        let team = try await resolveTeamID()
        let data = try await request("GET", "team/\(team)/time_entries", query: [
            URLQueryItem(name: "start_date", value: String(Int(start * 1000))),
            URLQueryItem(name: "end_date", value: String(Int(end * 1000))),
            URLQueryItem(name: "include_location_names", value: "true"),
        ])
        let now = Date().timeIntervalSince1970
        return (data["data"] as? [[String: Any]] ?? []).map { TimeEntry($0, now: now) }
    }

    public func createTimeEntry(taskID: String, start: Double, duration: Double, description: String,
                                billable: Bool, tag: String?) async throws -> String {
        let team = try await resolveTeamID()
        var body: [String: Any] = [
            "tid": taskID, "start": Int(start * 1000), "duration": Int(duration * 1000),
            "description": description, "billable": billable,
        ]
        if let tag, !tag.isEmpty { body["tags"] = [["name": tag]] }
        do {
            let data = try await request("POST", "team/\(team)/time_entries", body: body)
            return "\((data["data"] as? [String: Any])?["id"] ?? "")"
        } catch let e as ClickUpError where body["tags"] != nil && e.message.lowercased().contains("tag") {
            body.removeValue(forKey: "tags")
            let data = try await request("POST", "team/\(team)/time_entries", body: body)
            return "\((data["data"] as? [String: Any])?["id"] ?? "")"
        }
    }

    public func deleteTimeEntry(_ id: String) async throws {
        let team = try await resolveTeamID()
        try await request("DELETE", "team/\(team)/time_entries/\(id)")
    }

    /// Move an entry to another task (used when you fix an entry in the end-of-day review).
    public func updateTimeEntry(_ id: String, taskID: String, billable: Bool) async throws {
        let team = try await resolveTeamID()
        try await request("PUT", "team/\(team)/time_entries/\(id)", body: ["tid": taskID, "billable": billable])
    }

    public func setBillable(_ id: String, _ billable: Bool) async throws {
        let team = try await resolveTeamID()
        try await request("PUT", "team/\(team)/time_entries/\(id)", body: ["billable": billable])
    }

    // MARK: the running timer

    /// The timer running right now for you in ClickUp, from any device, or nil.
    public func currentTimer() async throws -> TimeEntry? {
        let team = try await resolveTeamID()
        let data = try await request("GET", "team/\(team)/time_entries/current")
        guard let d = data["data"] as? [String: Any], d["id"] != nil else { return nil }
        return TimeEntry(d, now: Date().timeIntervalSince1970)
    }

    /// Start ClickUp's timer on a task. ClickUp stops any other timer you had running.
    @discardableResult
    public func startTimer(taskID: String, description: String, billable: Bool) async throws -> TimeEntry? {
        let team = try await resolveTeamID()
        let data = try await request("POST", "team/\(team)/time_entries/start",
                                     body: ["tid": taskID, "description": description, "billable": billable])
        guard let d = data["data"] as? [String: Any] else { return nil }
        return TimeEntry(d, now: Date().timeIntervalSince1970)
    }

    /// Stop ClickUp's running timer. Returns the finished entry.
    @discardableResult
    public func stopTimer() async throws -> TimeEntry? {
        let team = try await resolveTeamID()
        let data = try await request("POST", "team/\(team)/time_entries/stop")
        guard let d = data["data"] as? [String: Any] else { return nil }
        return TimeEntry(d, now: Date().timeIntervalSince1970)
    }

    /// Open tasks assigned to you, with where they live.
    public func assignedOpenTasks(userID: Int) async throws -> [[String: Any]] {
        let team = try await resolveTeamID()
        var tasks: [[String: Any]] = []
        for page in 0..<50 {
            let data = try await request("GET", "team/\(team)/task", query: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "assignees[]", value: String(userID)),
                URLQueryItem(name: "subtasks", value: "true"),
                URLQueryItem(name: "include_closed", value: "false"),
            ])
            let batch = data["tasks"] as? [[String: Any]] ?? []
            tasks += batch
            if batch.isEmpty || (data["last_page"] as? Bool ?? true) { break }
        }
        return tasks
    }

    /// Every task in a list, including closed ones (time is often logged after a task is done).
    public func listTasks(_ listID: String) async throws -> [[String: Any]] {
        var tasks: [[String: Any]] = []
        for page in 0..<10 {
            let data = try await request("GET", "list/\(listID)/task", query: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "subtasks", value: "true"),
                URLQueryItem(name: "include_closed", value: "true"),
                URLQueryItem(name: "archived", value: "false"),
            ])
            let batch = data["tasks"] as? [[String: Any]] ?? []
            tasks += batch
            if batch.isEmpty || (data["last_page"] as? Bool ?? true) { break }
        }
        return tasks
    }

    public func task(_ id: String) async throws -> [String: Any] {
        try await request("GET", "task/\(id)")
    }
}
