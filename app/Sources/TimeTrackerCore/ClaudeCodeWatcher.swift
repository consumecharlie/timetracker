import Foundation

/// Notices the prompts you type into Claude Code on this Mac, from Claude Code's own history files
/// (~/.claude/projects/<project>/<session>.jsonl). Only your prompts are read: their time, the folder
/// the session ran in and, if allowed, the first ~100 characters. Claude's replies and tool output
/// are skipped. Each prompt becomes a "claude_prompt" line in this Mac's activity file.
public final class ClaudeCodeWatcher {
    let projectsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    var offsets: [String: UInt64]
    let offsetsFile = Paths.localDir.appendingPathComponent("claude-code-offsets.json")
    let iso1: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    let iso2 = ISO8601DateFormatter()

    public init() {
        if let saved = Files.readJSON([String: UInt64].self, from: offsetsFile) {
            offsets = saved
        } else {
            // First run: start from now, don't import old history.
            offsets = [:]
            for file in Self.sessionFiles(projectsDir) { offsets[file.path] = Self.size(file) }
            try? Files.writeJSON(offsets, to: offsetsFile)
        }
    }

    static func sessionFiles(_ dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return projects.flatMap { p in
            ((try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
        }
    }

    static func size(_ url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// New prompts since the last call, as activity lines ready to append.
    public func poll(includeText: Bool) -> [[String: Any]] {
        var events: [[String: Any]] = []
        var changed = false
        for file in Self.sessionFiles(projectsDir) {
            let size = Self.size(file)
            let from = offsets[file.path] ?? 0
            if size == from { continue }
            if size < from { offsets[file.path] = 0; changed = true; continue }  // rewritten; pick up next time
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            try? handle.seek(toOffset: from)
            guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { continue }
            let complete = data[data.startIndex...lastNewline]
            offsets[file.path] = from + UInt64(complete.count)
            changed = true
            for line in complete.split(separator: 0x0A) {
                if let e = prompt(from: Data(line), includeText: includeText) { events.append(e) }
            }
        }
        if changed { try? Files.writeJSON(offsets, to: offsetsFile) }
        return events
    }

    func prompt(from line: Data, includeText: Bool) -> [String: Any]? {
        guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              d["type"] as? String == "user", (d["isMeta"] as? Bool) != true, (d["isSidechain"] as? Bool) != true,
              let msg = d["message"] as? [String: Any] else { return nil }
        var text = ""
        if let s = msg["content"] as? String {
            text = s
        } else if let parts = msg["content"] as? [[String: Any]] {
            if parts.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }  // tool output, not you
            text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " ")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.hasPrefix("<") { return nil }  // slash-command plumbing, system notes
        guard let stamp = d["timestamp"] as? String,
              let date = iso1.date(from: stamp) ?? iso2.date(from: stamp) else { return nil }
        let cwd = d["cwd"] as? String ?? ""
        // TimeTracker's own sorting runs Claude Code in a temporary "tt-claude-…" folder: not your prompts.
        if cwd.contains("/tt-claude-") || (cwd as NSString).lastPathComponent.hasPrefix("tt-claude-") { return nil }
        var event: [String: Any] = [
            "ts": date.timeIntervalSince1970, "event": "claude_prompt",
            "folder": cwd.isEmpty ? "unknown folder" : (cwd as NSString).lastPathComponent,
        ]
        if includeText {
            let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            event["text"] = first.count > 100 ? String(first.prefix(100)) + "…" : first
        }
        return event
    }
}
