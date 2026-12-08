import Foundation

/// Granola's public API (public-api.granola.ai), read with your personal API key.
public enum Granola {
    public static let keychainService = "timetracker-granola"
    static let base = URL(string: "https://public-api.granola.ai/v1")!

    public struct GranolaError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// GET a path with the key; returns the decoded JSON.
    static func get(_ path: String, query: [URLQueryItem], key: String) async throws -> Any {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query
        var req = URLRequest(url: comps.url!, timeoutInterval: 30)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw GranolaError(message: "Granola → \(status): \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// A meeting you recorded in Granola, with the times you were actually in it.
    public struct Meeting {
        public var id: String
        public var title: String
        public var start: Double
        public var end: Double
        public var attendees: [String]   // "Name (domain)"
        public var organiser: String

        public init(id: String, title: String, start: Double, end: Double, attendees: [String], organiser: String) {
            self.id = id; self.title = title; self.start = start; self.end = end
            self.attendees = attendees; self.organiser = organiser
        }

        /// How it appears in the activity Claude reads.
        public var label: String {
            var out = title
            if !attendees.isEmpty {
                out += " — with " + attendees.prefix(8).joined(separator: ", ") + (attendees.count > 8 ? " +\(attendees.count - 8) more" : "")
            }
            return out
        }
    }

    static func date(_ any: Any?) -> Double? {
        guard let s = any as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)?.timeIntervalSince1970
    }

    /// Meetings you recorded that overlap [start, end]. Times come from the first and last transcript
    /// lines (when you were really there, overruns included), else from the calendar event.
    /// Only titles, times and attendees are used; transcript text is never kept.
    public static func meetings(start: Double, end: Double, key: String) async throws -> [Meeting] {
        let since = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: start - 6 * 3600))
        var ids: [String] = []
        var cursor: String? = nil
        for _ in 0..<10 {
            var q = [URLQueryItem(name: "created_after", value: since)]
            if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
            guard let page = try await get("notes", query: q, key: key) as? [String: Any] else { break }
            for n in page["notes"] as? [[String: Any]] ?? [] {
                guard let id = n["id"] as? String, (n["deleted_at"] == nil || n["deleted_at"] is NSNull) else { continue }
                if let created = date(n["created_at"]), created > end { continue }
                ids.append(id)
            }
            cursor = page["cursor"] as? String
            if (page["hasMore"] as? Bool) != true || cursor == nil { break }
        }

        var out: [Meeting] = []
        for id in ids {
            guard let n = try? await get("notes/\(id)", query: [URLQueryItem(name: "include", value: "transcript")], key: key)
                    as? [String: Any] else { continue }
            let event = n["calendar_event"] as? [String: Any] ?? [:]
            let lines = n["transcript"] as? [[String: Any]] ?? []
            let mStart = lines.compactMap { date($0["start_time"]) }.min() ?? date(event["scheduled_start_time"]) ?? date(n["created_at"])
            let mEnd = lines.compactMap { date($0["end_time"]) }.max() ?? date(event["scheduled_end_time"])
            guard let mStart, let mEnd, mEnd > mStart, mEnd > start, mStart < end else { continue }
            let people = (n["attendees"] as? [[String: Any]] ?? []).map { a -> String in
                let name = a["name"] as? String ?? ""
                let email = a["email"] as? String ?? ""
                let domain = email.split(separator: "@").last.map(String.init) ?? ""
                return name.isEmpty ? email : (domain.isEmpty ? name : "\(name) (\(domain))")
            }
            let title = (event["event_title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (n["title"] as? String ?? "Meeting")
            out.append(Meeting(id: id, title: title, start: mStart, end: mEnd, attendees: people,
                               organiser: event["organiser"] as? String ?? ""))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The structure of a value with every string, number and date replaced by its type, so it can be
    /// inspected without exposing any meeting content.
    public static func shape(_ v: Any, depth: Int = 0) -> Any {
        if depth > 6 { return "…" }
        if let d = v as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, x) in d { out[k] = shape(x, depth: depth + 1) }
            return out
        }
        if let a = v as? [Any] { return a.isEmpty ? [] : [shape(a[0], depth: depth + 1), "(\(a.count) items)"] }
        if v is String { return "string" }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? "bool" : "number" }
        if v is NSNull { return "null" }
        return "\(type(of: v))"
    }

    /// Connection test: lists your notes from the last week and saves only the shape of the reply.
    public static func testConnection(key: String) async throws -> (count: Int, shapeFile: URL) {
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-7 * 86400))
        let json = try await get("notes", query: [URLQueryItem(name: "created_after", value: since)], key: key)
        var shaped: [String: Any] = ["list": shape(json)]
        // One meeting's full record too (attendees, calendar event, transcript timing may only be here).
        if let d = json as? [String: Any], let notes = d["notes"] as? [[String: Any]], let id = notes.first?["id"] as? String {
            if let detail = try? await get("notes/\(id)", query: [], key: key) { shaped["note"] = shape(detail) }
            if let withTranscript = try? await get("notes/\(id)", query: [URLQueryItem(name: "include", value: "transcript")], key: key) {
                shaped["noteWithTranscript"] = shape(withTranscript)
            }
        }
        let file = Paths.localDir.appendingPathComponent("granola-shape.json")
        let data = try JSONSerialization.data(withJSONObject: shaped, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: Paths.localDir, withIntermediateDirectories: true)
        try data.write(to: file)
        var count = 0
        if let d = json as? [String: Any] {
            for v in d.values { if let a = v as? [Any] { count = max(count, a.count) } }
        } else if let a = json as? [Any] { count = a.count }
        return (count, file)
    }
}
