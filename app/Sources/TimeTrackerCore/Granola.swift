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
