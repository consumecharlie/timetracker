import Foundation

/// A conversation you work in: a Claude chat, a Claude Code session, or a Claude Code project folder.
public struct ContextRef: Codable, Hashable, Identifiable {
    public var key: String
    public var label: String
    public var id: String { key }
    public init(key: String, label: String) { self.key = key; self.label = label }
}

/// Which project (and task) a conversation belongs to.
public struct ContextAssignment: Codable, Equatable {
    public var key: String
    public var label: String
    public var listID: String
    public var listName: String
    public var taskID: String
    public var taskName: String
    public var updatedAt: Double
    public var source: String   // "you" (set or confirmed by you)
    public init(key: String, label: String, listID: String, listName: String, taskID: String, taskName: String,
                updatedAt: Double, source: String) {
        self.key = key; self.label = label; self.listID = listID; self.listName = listName
        self.taskID = taskID; self.taskName = taskName; self.updatedAt = updatedAt; self.source = source
    }
}

/// Remembered conversation → project links, shared by every Mac through iCloud.
public enum ContextMemory {
    static var file: URL { Paths.sharedDir.appendingPathComponent("conversations.json") }

    public static func all() -> [String: ContextAssignment] {
        Files.readJSON([String: ContextAssignment].self, from: file) ?? [:]
    }

    public static func set(_ ctx: ContextRef, task: ClickTask) {
        var m = all()
        m[ctx.key] = ContextAssignment(key: ctx.key, label: ctx.label, listID: task.listID, listName: task.list,
                                       taskID: task.id, taskName: task.name, updatedAt: Date().timeIntervalSince1970, source: "you")
        try? Files.writeJSON(m, to: file)
    }

    public static func forget(_ key: String) {
        var m = all()
        m.removeValue(forKey: key)
        try? Files.writeJSON(m, to: file)
    }

    /// Recently seen conversations without a link, for the Conversations page.
    static var seenFile: URL { Paths.sharedDir.appendingPathComponent("conversations-seen.json") }

    public static func seen() -> [String: ContextRef] {
        Files.readJSON([String: ContextRef].self, from: seenFile) ?? [:]
    }

    public static func noteSeen(_ refs: [ContextRef]) {
        guard !refs.isEmpty else { return }
        var s = seen()
        for r in refs { s[r.key] = r }
        try? Files.writeJSON(s, to: seenFile)
    }
}

public enum Projects {
    /// The conversation a stretch of activity is in, if any.
    public static func context(of seg: Segment) -> ContextRef? {
        let url = seg.url
        let title = seg.title
            .replacingOccurrences(of: #"\s+[-–—]\s+Claude( Code)?\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let r = url.range(of: #"claude\.ai/chat/[0-9a-f-]{8,}"#, options: .regularExpression) {
            let id = url[r].split(separator: "/").last.map(String.init) ?? ""
            return ContextRef(key: "claude-chat:\(id)", label: title.isEmpty ? "Claude chat" : title)
        }
        if let r = url.range(of: #"session_[A-Za-z0-9]+"#, options: .regularExpression), url.contains("claude.ai") {
            return ContextRef(key: "claude-code:\(url[r])", label: title.isEmpty ? "Claude Code session" : title)
        }
        return nil
    }

    /// Conversations in a stretch: Claude chats and sessions, plus Claude Code project folders from prompts.
    public static func contexts(of segs: ArraySlice<Segment>) -> [ContextRef] {
        var out: [ContextRef] = []
        for s in segs {
            if let c = context(of: s), !out.contains(c) { out.append(c) }
            for p in s.prompts {
                // "in <folder>: ..." → the folder
                let folder = p.label.replacingOccurrences(of: #"^in\s+"#, with: "", options: .regularExpression)
                    .components(separatedBy: ":").first?.trimmingCharacters(in: .whitespaces) ?? ""
                if !folder.isEmpty {
                    let c = ContextRef(key: "folder:\(folder.lowercased())", label: "\(folder) (Claude Code folder)")
                    if !out.contains(c) { out.append(c) }
                }
            }
        }
        return out
    }

    public static func isReview(_ t: ClickTask) -> Bool {
        let n = t.name.lowercased()
        return n.contains("review") || n.contains("post-mortem") || n.contains("post mortem")
    }

    static let managingWords = ["project management", "client communication", "meeting", "kickoff", "share ", "share edit",
                                "post overview", "regroup", "checklist", "submit", "intake", "setup", "set up", "send "]
    static let productionWords = ["edit", "revision", "color", "grading", "animatic", "storyboard", "motion", "design",
                                  "sound", "audio", "mix", "master", "export", "caption", "subtitle", "graphics", "script",
                                  "cut", "spinoff", "spin-off", "render", "footage", "dump", "backup"]

    static func isDone(_ t: ClickTask) -> Bool { t.statusType == "closed" || t.statusType == "done" }

    /// The project's current hands-on task: open, a production stage (Edit, Revisions, Color, Animatic…),
    /// not a review or management task; assigned to you and in progress first.
    public static func activeTask(listID: String, catalog: Catalog) -> ClickTask? {
        guard !listID.isEmpty else { return nil }
        let inList = catalog.tasks.values.filter { $0.listID == listID && !isReview($0) }
        func isProduction(_ t: ClickTask) -> Bool {
            let n = t.name.lowercased()
            return productionWords.contains { n.contains($0) } && !managingWords.contains { n.contains($0) }
        }
        func score(_ t: ClickTask) -> Int {
            var s = 0
            if isProduction(t) { s += 100 }
            if !isDone(t) { s += 50 }
            if t.status.lowercased().contains("progress") { s += 30 }
            if t.assigned { s += 20 }
            return s
        }
        return inList.filter(isProduction).max { a, b in
            score(a) != score(b) ? score(a) < score(b) : a.seconds < b.seconds
        }
    }

    /// Apps where you're doing the work yourself (so the time is never a review of someone else's).
    static let doingApps: Set<String> = ["Claude", "Claude Code", "Jump Desktop", "Adobe Premiere Pro", "Premiere Pro",
                                         "Adobe After Effects", "After Effects", "Descript", "Finder", "Terminal",
                                         "Ghostty", "iTerm2", "Warp", "DaVinci Resolve", "Figma"]
    static let carryApps: Set<String> = ["Jump Desktop", "Adobe Premiere Pro", "Premiere Pro", "Adobe After Effects",
                                         "After Effects", "Descript", "Finder", "DaVinci Resolve"]

    /// Rules applied after Claude picks: your conversation links, no review tasks for your own work, and
    /// remote or editing stretches without their own clue taking the project of the conversation next to them.
    public static func applyRules(_ blocks: [Block], _ segments: [Segment], catalog: Catalog,
                                  memory: [String: ContextAssignment], cfg: AppConfig) -> [Block] {
        var out = blocks
        var projectOf: [Int: String] = [:]   // block index → list ID from a conversation link
        for i in out.indices {
            let segs = segments[out[i].first...out[i].last]
            let apps = Set(segs.map(\.app))
            // 1. A conversation you linked decides the project (and task, if it's still open).
            let linked = contexts(of: segs).compactMap { memory[$0.key] }
            if let a = linked.first {
                projectOf[i] = a.listID
                if let t = catalog.tasks[a.taskID], !isDone(t), !isReview(t) || apps.isDisjoint(with: doingApps) {
                    out[i].kind = "task"; out[i].taskID = t.id
                } else if let t = activeTask(listID: a.listID, catalog: catalog) {
                    out[i].kind = "task"; out[i].taskID = t.id
                }
                out[i].confidence = max(out[i].confidence, 0.92)
                out[i].reason = "Linked conversation (\(a.label)) → \(a.listName). " + out[i].reason
            }
            // 2. Review tasks only for other people's work.
            if let t = catalog.tasks[out[i].taskID], isReview(t), !apps.isDisjoint(with: doingApps) {
                if let p = activeTask(listID: t.listID, catalog: catalog) {
                    out[i].taskID = p.id
                    out[i].reason = "Your own work, not a review: moved to \(p.name). " + out[i].reason
                } else {
                    out[i].confidence = min(out[i].confidence, 0.5)  // keep, but ask
                }
            }
            if projectOf[i] == nil, let t = catalog.tasks[out[i].taskID], !t.listID.isEmpty,
               !(t.location.contains("Time Tracking") || t.list == "Billable Hours") {
                projectOf[i] = t.listID
            }
        }
        // 3. Remote / editing stretches with no project of their own take a neighbour's (within 10 minutes).
        for i in out.indices where projectOf[i] == nil {
            let segs = segments[out[i].first...out[i].last]
            let dominant = Dictionary(grouping: segs, by: \.app).mapValues { $0.reduce(0) { $0 + $1.duration } }
                .max { $0.value < $1.value }?.key ?? ""
            guard carryApps.contains(dominant), contexts(of: segs).isEmpty else { continue }
            let start = segments[out[i].first].start, end = segments[out[i].last].end
            var best: (listID: String, gap: Double)? = nil
            for j in out.indices where j != i {
                guard let lid = projectOf[j] else { continue }
                let gap = j < i ? start - segments[out[j].last].end : segments[out[j].first].start - end
                if gap >= 0 && gap <= 600 && (best == nil || gap < best!.gap) { best = (lid, gap) }
            }
            if let best, let p = activeTask(listID: best.listID, catalog: catalog) {
                out[i].kind = "task"
                out[i].taskID = p.id
                out[i].confidence = min(max(out[i].confidence, 0.6), 0.75)  // flagged for a look
                out[i].reason = "\(dominant) next to work on \(p.list): same project. " + out[i].reason
            }
        }
        return out
    }
}
