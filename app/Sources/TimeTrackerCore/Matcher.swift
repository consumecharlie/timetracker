import Foundation

/// One proposed or posted entry.
public struct EntryRow: Codable, Identifiable, Equatable {
    public var id: String = UUID().uuidString
    public var day: String
    public var start: Double
    public var end: Double
    public var kind: String
    public var taskID: String
    public var taskName: String
    public var location: String
    public var confidence: Double
    public var description: String
    public var reason: String
    public var apps: [String]
    // Set when posted
    public var entryID: String? = nil
    public var postedAt: Double? = nil
    public var reviewed: Bool? = nil
    public var undone: Bool? = nil
    // Test-a-day only: what you logged by hand for the same time
    public var actualTaskID: String? = nil
    public var actualTaskName: String? = nil
    // Timer blocks: posted automatically; low-confidence ones are flagged for the end-of-day review
    public var flagged: Bool? = nil
    public var blockID: String? = nil
    /// Conversations this entry's time was in (so a fix can link them to the right project).
    public var contexts: [ContextRef]? = nil

    public var minutes: Double { (end - start) / 60 }
    public var matchesActual: Bool? {
        guard let a = actualTaskID, !a.isEmpty else { return nil }
        return a == taskID
    }
}

public struct RunResult {
    public var day: String
    public var model: String
    public var segments = 0
    public var posted: [EntryRow] = []
    public var review: [EntryRow] = []
    public var personal: [EntryRow] = []
    public var usage = Usage()
    public var pendingMachines: [String] = []

    /// Minutes where the draft picked the same task you did, out of the minutes you logged anything.
    public var accuracy: (agree: Double, total: Double)? {
        let logged = (posted + review).filter { $0.kind == "task" && ($0.actualTaskID ?? "") != "" }
        guard !logged.isEmpty else { return nil }
        return (logged.filter { $0.matchesActual == true }.reduce(0) { $0 + $1.minutes },
                logged.reduce(0) { $0 + $1.minutes })
    }
}

struct MatcherState: Codable {
    var handled: [String: [[Double]]] = [:]
}

/// What stopping the timer produced.
public struct SortResult {
    public var start: Double
    public var end: Double
    public var posted: [EntryRow] = []
    public var personal: [EntryRow] = []
    public var usage = Usage()
    /// No activity was recorded for the block, so the placeholder entry was kept as it was.
    public var keptPlaceholder = false
    public var flaggedCount: Int { posted.filter { $0.flagged == true }.count }
    public var postedMinutes: Double { posted.reduce(0) { $0 + $1.minutes } }
}

public typealias ClassifyFn = (_ segments: [Segment], _ catalog: Catalog, _ rules: String, _ context: String) throws -> ([Block], Usage)

public enum Matcher {
    /// Process one day: find new attended time, ask Claude, post confident entries, queue the rest.
    /// With `dryRun`, nothing is posted or remembered, and every row is compared to your own entries.
    public static func processDay(_ day: Date, cfg: AppConfig, clickUp cu: ClickUpAPI, catalog: Catalog,
                                  model: String, dryRun: Bool, meetings: [Granola.Meeting] = [],
                                  now: Double = Date().timeIntervalSince1970,
                                  classify: ClassifyFn? = nil) async throws -> RunResult {
        let dayKey = Date.dayString(day)
        var result = RunResult(day: dayKey, model: model)
        let (dayStart, dayEnd) = Activity.dayBounds(day)
        let loaded = Activity.loadSamples(root: Paths.sharedDir, day: day)
        result.pendingMachines = loaded.pending
        if loaded.samples.isEmpty { return result }

        let cutoff = min(dayEnd, Activity.syncCutoff(loaded.samples, now: now, cfg))
        var segments = Activity.overlayMeetings(Activity.clip(Activity.timeline(loaded.samples, cfg), dayStart, cutoff),
                                                meetings, start: dayStart, end: cutoff)
        let existing = try await cu.timeEntries(start: dayStart, end: dayEnd)
        var state = Files.readJSON(MatcherState.self, from: Paths.stateFile) ?? MatcherState()
        if !dryRun {
            // Never overlap anything already in ClickUp, or time already dealt with.
            var taken = existing.map { ($0.start, $0.end) }
            taken += (state.handled[dayKey] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
            segments = Activity.subtract(segments, taken)
        }
        result.segments = segments.count
        if segments.isEmpty { return result }

        let rules = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        // In a test, your own entries are the answers being scored against, so Claude doesn't see them.
        let context = dryRun ? "" : existing.sorted { $0.start < $1.start }.suffix(15).map {
            "- \(fmtTime($0.start))–\(fmtTime($0.end)) \($0.taskName)" + ($0.listName.isEmpty ? "" : " [\($0.listName)]")
        }.joined(separator: "\n")
        let runs = cfg.splitByApp ? Activity.appRuns(segments, minSeconds: cfg.appSwitchMinSeconds) : nil
        let classifyFn: ClassifyFn = classify ?? { segs, cat, rules, ctx in
            try Classifier.classify(segs, catalog: cat, rules: rules, context: ctx, cfg: cfg, model: model, runs: runs)
        }
        let memory = ContextMemory.all()
        segments = annotate(segments, memory)
        var (blocks, usage) = try classifyFn(segments, catalog, rules, context)
        if let runs { blocks = Self.blocksForRuns(runs, blocks, segments, cfg) }
        blocks = mergeSameTask(Projects.applyRules(blocks, segments, catalog: catalog, memory: memory, cfg: cfg), segments, cfg)
        result.usage = usage
        ContextMemory.noteSeen(Projects.contexts(of: segments[...]))

        var pieces = split(blocks, segments, cfg)
        var holdFrom = cutoff
        // The block still going at the cutoff waits for the next run, so it posts as one entry.
        if !dryRun, let last = pieces.last, cutoff - last.end < cfg.holdTrailingMinutes * 60 {
            holdFrom = last.start
            pieces.removeLast()
        }

        for p in pieces {
            let b = p.block
            let task = catalog.tasks[b.taskID]
            var row = EntryRow(day: dayKey, start: p.start, end: p.end, kind: b.kind, taskID: b.taskID,
                               taskName: task?.name ?? "", location: task?.location ?? "", confidence: b.confidence,
                               description: b.description, reason: b.reason,
                               apps: Array(Set(segments[b.first...b.last].map(\.app).filter { !$0.isEmpty })).sorted())
            if dryRun {
                let actual = bestOverlap(existing, p.start, p.end)
                row.actualTaskID = actual?.taskID ?? ""
                row.actualTaskName = actual?.taskName ?? ""
            }
            if b.kind == "non_work" {
                result.personal.append(row)
            } else if b.kind == "task" && cfg.autoPost && b.confidence >= cfg.confidenceThreshold, let task {
                if !dryRun {
                    row.entryID = try await cu.createTimeEntry(taskID: task.id, start: p.start, duration: p.end - p.start,
                                                               description: b.description,
                                                               billable: task.billable ?? cfg.defaultBillable, tag: cfg.entryTag)
                    row.postedAt = now
                    Ledger.append(row)
                }
                result.posted.append(row)
            } else {
                result.review.append(row)
            }
        }

        if !dryRun {
            for row in result.review { ReviewQueue.add(row) }
            var handled = state.handled[dayKey] ?? []
            handled += segments.filter { $0.start < holdFrom }.map { [$0.start, min($0.end, holdFrom)] }
            state.handled[dayKey] = handled
            let oldest = Date.dayString(Date(timeIntervalSince1970: now - 3 * 86400))
            state.handled = state.handled.filter { $0.key >= oldest }
            try? Files.writeJSON(state, to: Paths.stateFile)
            UsageLog.append(result, at: now)
        }
        return result
    }

    /// One block per app run, taking the task Claude gave most of that run's time; then neighbouring
    /// runs with the same task become one entry.
    static func blocksForRuns(_ runs: [ClosedRange<Int>], _ blocks: [Block], _ segments: [Segment], _ cfg: AppConfig) -> [Block] {
        var perRun: [Block] = []
        for r in runs {
            var best: Block? = nil, bestTime = -1.0
            for b in blocks {
                let lo = max(b.first, r.lowerBound), hi = min(b.last, r.upperBound)
                guard lo <= hi else { continue }
                let t = segments[lo...hi].reduce(0) { $0 + $1.duration }
                if t > bestTime { best = b; bestTime = t }
            }
            var b = best ?? Block(first: 0, last: 0, kind: "unclear", taskID: "", confidence: 0,
                                  description: "Unassigned activity", reason: "Not assigned by the model")
            b.first = r.lowerBound
            b.last = r.upperBound
            perRun.append(b)
        }
        // Neighbours on the same task are merged after the project rules (mergeSameTask), so each
        // conversation keeps its own project first.
        return perRun
    }

    /// Sort one timer block: split the recorded activity between `start` and `end` into entries, post them
    /// all (low-confidence ones flagged for review, unplaceable time kept on the placeholder task), then
    /// delete the placeholder entry. Time you weren't at any Mac isn't logged. Other entries already in
    /// ClickUp for that time (a timer you ran on a real task) are left alone and not double-counted.
    public static func sortBlock(start: Double, end: Double, placeholderEntryID: String?, cfg: AppConfig,
                                 clickUp cu: ClickUpAPI, catalog: Catalog, model: String,
                                 meetings: [Granola.Meeting] = [],
                                 now: Double = Date().timeIntervalSince1970,
                                 classify: ClassifyFn? = nil) async throws -> SortResult {
        var result = SortResult(start: start, end: end)
        let blockID = placeholderEntryID ?? "block-\(Int(start))"

        // Every local day the block touches.
        var samples: [Sample] = []
        var day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: start))
        while day.timeIntervalSince1970 < end {
            samples += Activity.loadSamples(root: Paths.sharedDir, day: day).samples
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }
        var segments = Activity.overlayMeetings(Activity.clip(Activity.timeline(samples, cfg), start, end),
                                                meetings, start: start, end: end)
        let others = try await cu.timeEntries(start: start, end: end)
            .filter { $0.id != placeholderEntryID && $0.taskID != cfg.placeholderTaskID }
        segments = Activity.subtract(segments, others.map { ($0.start, $0.end) })
        if segments.isEmpty {
            result.keptPlaceholder = true
            return result
        }

        let rules = (try? String(contentsOf: Paths.rulesFile, encoding: .utf8)) ?? ""
        let context = others.sorted { $0.start < $1.start }.map {
            "- \(fmtTime($0.start))–\(fmtTime($0.end)) \($0.taskName)" + ($0.listName.isEmpty ? "" : " [\($0.listName)]")
        }.joined(separator: "\n")
        let runs = cfg.splitByApp ? Activity.appRuns(segments, minSeconds: cfg.appSwitchMinSeconds) : nil
        let classifyFn: ClassifyFn = classify ?? { segs, cat, rules, ctx in
            try Classifier.classify(segs, catalog: cat, rules: rules, context: ctx, cfg: cfg, model: model, runs: runs)
        }
        let memory = ContextMemory.all()
        segments = annotate(segments, memory)
        var (blocks, usage) = try classifyFn(segments, catalog, rules, context)
        if let runs { blocks = blocksForRuns(runs, blocks, segments, cfg) }
        blocks = mergeSameTask(Projects.applyRules(blocks, segments, catalog: catalog, memory: memory, cfg: cfg), segments, cfg)
        result.usage = usage
        ContextMemory.noteSeen(Projects.contexts(of: segments[...]))

        for p in split(blocks, segments, cfg) {
            let b = p.block
            var task = catalog.tasks[b.taskID]
            var row = EntryRow(day: Date.dayString(Date(timeIntervalSince1970: p.start)), start: p.start, end: p.end,
                               kind: b.kind, taskID: b.taskID, taskName: task?.name ?? "", location: task?.location ?? "",
                               confidence: b.confidence, description: b.description, reason: b.reason,
                               apps: Array(Set(segments[b.first...b.last].map(\.app).filter { !$0.isEmpty })).sorted())
            row.blockID = blockID
            let ctx = Projects.contexts(of: segments[b.first...b.last])
            row.contexts = ctx.isEmpty ? nil : ctx
            if b.kind == "non_work" {
                result.personal.append(row)
                continue
            }
            if b.kind != "task" || task == nil {
                // Couldn't place it: keep the time on the placeholder task and ask at the end of the day.
                task = ClickTask(id: cfg.placeholderTaskID, name: "Unsorted", billable: false)
                row.taskID = cfg.placeholderTaskID
                row.taskName = ""
                row.kind = "unclear"
            }
            row.flagged = row.kind != "task" || b.confidence < cfg.reviewBelowConfidence
            row.entryID = try await cu.createTimeEntry(taskID: task!.id, start: p.start, duration: p.end - p.start,
                                                       description: b.description,
                                                       billable: task!.billable ?? cfg.defaultBillable, tag: cfg.entryTag)
            row.postedAt = now
            Ledger.append(row)
            result.posted.append(row)
        }
        if let placeholderEntryID { try await cu.deleteTimeEntry(placeholderEntryID) }
        UsageLog.append(RunResult(day: Date.dayString(Date(timeIntervalSince1970: start)), model: model,
                                  segments: segments.count, posted: result.posted, usage: usage), at: now)
        return result
    }

    /// Tell Claude about conversations you've linked to a project.
    static func annotate(_ segments: [Segment], _ memory: [String: ContextAssignment]) -> [Segment] {
        segments.map { seg in
            var s = seg
            if let c = Projects.context(of: seg), let a = memory[c.key] {
                s.hint = "linked by Michael to project \(a.listName), task \(a.taskName)"
            }
            return s
        }
    }

    /// Fix an entry from the end-of-day review: move it to the right task in ClickUp and learn from it.
    public static func fix(_ row: EntryRow, task: ClickTask, cfg: AppConfig, clickUp cu: ClickUpAPI) async throws {
        guard let id = row.entryID else { return }
        try await cu.updateTimeEntry(id, taskID: task.id, billable: task.billable ?? cfg.defaultBillable)
        var r = row
        r.taskID = task.id
        r.taskName = task.name
        r.location = task.location
        r.kind = "task"
        r.reviewed = true
        Ledger.append(r)
        if task.id != row.taskID { Rules.addCorrection(row, chosen: task) }
        // The conversations in this time belong to this task's project from now on.
        if !task.listID.isEmpty { for c in row.contexts ?? [] { ContextMemory.set(c, task: task) } }
    }

    public static func markReviewed(_ row: EntryRow, catalog: Catalog? = nil) {
        var r = row
        r.reviewed = true
        Ledger.append(r)
        // "Looks right" confirms the link for the conversations in it.
        if let t = catalog?.tasks[row.taskID], !t.listID.isEmpty, !Projects.isReview(t) {
            for c in row.contexts ?? [] { ContextMemory.set(c, task: t) }
        }
    }

    /// Posted entries waiting for a look: flagged, not yet reviewed or deleted, from the last few days.
    public static func flaggedRows(days: Int = 3) -> [EntryRow] {
        (0..<days).flatMap { offset in
            Ledger.rows(day: Date.dayString(Date(timeIntervalSince1970: Date().timeIntervalSince1970 - Double(offset) * 86400)))
        }
        .filter { $0.flagged == true && $0.reviewed != true && $0.undone != true && ($0.entryID ?? "") != "" }
        .sorted { $0.start < $1.start }
    }

    /// Neighbouring blocks on the same task become one (after the project rules).
    static func mergeSameTask(_ blocks: [Block], _ segments: [Segment], _ cfg: AppConfig) -> [Block] {
        var merged: [Block] = []
        for b in blocks {
            if var last = merged.last, last.kind == b.kind, last.taskID == b.taskID, !b.taskID.isEmpty,
               segments[b.first].start - segments[last.last].end <= cfg.maxGapInsideEntrySeconds {
                last.last = b.last
                last.confidence = min(last.confidence, b.confidence)
                if !b.description.isEmpty && !last.description.contains(b.description) && last.description.count < 80 {
                    last.description += "; " + b.description
                }
                merged[merged.count - 1] = last
            } else {
                merged.append(b)
            }
        }
        return merged
    }

    struct Piece { var block: Block; var start: Double; var end: Double }

    /// Split blocks at long breaks and drop slivers.
    static func split(_ blocks: [Block], _ segments: [Segment], _ cfg: AppConfig) -> [Piece] {
        var pieces: [Piece] = []
        for b in blocks {
            var runStart = segments[b.first].start, runEnd = segments[b.first].end
            if b.first < b.last {
                for seg in segments[(b.first + 1)...b.last] {
                    if seg.start - runEnd > cfg.maxGapInsideEntrySeconds {
                        pieces.append(Piece(block: b, start: runStart, end: runEnd))
                        runStart = seg.start
                    }
                    runEnd = seg.end
                }
            }
            pieces.append(Piece(block: b, start: runStart, end: runEnd))
        }
        return pieces.filter { $0.end - $0.start >= cfg.minEntrySeconds }
    }

    static func bestOverlap(_ entries: [TimeEntry], _ start: Double, _ end: Double) -> TimeEntry? {
        var best: TimeEntry? = nil, bestOverlap = 0.0
        for e in entries {
            let overlap = min(end, e.end) - max(start, e.start)
            if overlap > bestOverlap { best = e; bestOverlap = overlap }
        }
        return best
    }

    /// Delete every entry TimeTracker posted on `day`, and let the next run reconsider that time.
    public static func undo(day: String, clickUp cu: ClickUpAPI) async throws -> Int {
        let rows = Ledger.rows(day: day).filter { ($0.entryID ?? "") != "" && $0.undone != true }
        for row in rows {
            try await cu.deleteTimeEntry(row.entryID!)
            var r = row
            r.undone = true
            Ledger.append(r)
        }
        var state = Files.readJSON(MatcherState.self, from: Paths.stateFile) ?? MatcherState()
        state.handled.removeValue(forKey: day)
        try? Files.writeJSON(state, to: Paths.stateFile)
        return rows.count
    }

    /// Post one entry from review, optionally to a different task than suggested.
    public static func accept(_ item: EntryRow, task: ClickTask, cfg: AppConfig, clickUp cu: ClickUpAPI) async throws {
        var row = item
        row.entryID = try await cu.createTimeEntry(taskID: task.id, start: item.start, duration: item.end - item.start,
                                                   description: item.description,
                                                   billable: task.billable ?? cfg.defaultBillable, tag: cfg.entryTag)
        row.postedAt = Date().timeIntervalSince1970
        row.reviewed = true
        row.taskID = task.id
        row.taskName = task.name
        row.location = task.location
        Ledger.append(row)
        ReviewQueue.remove(item)
        if task.id != item.taskID { Rules.addCorrection(item, chosen: task) }
    }
}

// MARK: - shared files in iCloud

/// Entries waiting for a look. One file per item so two Macs never edit the same file.
public enum ReviewQueue {
    public static func add(_ row: EntryRow) {
        try? Files.writeJSON(row, to: Paths.reviewDir.appendingPathComponent("\(row.id).json"))
    }
    public static func all() -> [EntryRow] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: Paths.reviewDir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }
            .compactMap { Files.readJSON(EntryRow.self, from: Paths.reviewDir.appendingPathComponent($0)) }
            .sorted { $0.start < $1.start }
    }
    public static func remove(_ row: EntryRow) {
        try? FileManager.default.removeItem(at: Paths.reviewDir.appendingPathComponent("\(row.id).json"))
    }
}

/// Every entry TimeTracker posted, by day. Used for undo and the panel's "auto" badges.
public enum Ledger {
    static func file(_ day: String) -> URL { Paths.logDir.appendingPathComponent("\(day).jsonl") }

    public static func append(_ row: EntryRow) {
        guard let data = try? JSONEncoder().encode(row),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return }
        Files.appendLine(obj, to: file(row.day))
    }

    /// Latest record per entry.
    public static func rows(day: String) -> [EntryRow] {
        var latest: [String: EntryRow] = [:]
        var order: [String] = []
        for d in Files.readLines(file(day)) {
            guard let data = try? JSONSerialization.data(withJSONObject: d),
                  let row = try? JSONDecoder().decode(EntryRow.self, from: data) else { continue }
            let key = row.entryID ?? row.id
            if latest[key] == nil { order.append(key) }
            latest[key] = row
        }
        return order.compactMap { latest[$0] }
    }
}

public enum Rules {
    public static let starter = """
    # TimeTracker rules

    Plain-English rules Claude follows when it picks a task. Edit freely; they're reread every run.
    Corrections you make in review are added at the bottom automatically.

    ## Standing tasks
    - Email and Slack triage first thing in the morning, before any project work: Morning Catch Up.
    - Catching up on Slack later in the day, not about one specific project: Slack Response / Catch Up.
    - Going through ClickUp notifications, comments and task updates, not about one project: ClickUp Response / Catch Up.
    - Building internal tools, scripts, Claude skills and automations for Consume Media: Automating
      (unless it's clearly for a named initiative that has its own task).
    - Helping teammates with computers, accounts, software: IT Support.
    - Internal team calls (only Consume people): Internal Meetings. Calls with a client: Client Meetings
      or that project's client meeting task.

    ## Projects
    - Email, Slack or Frame.io activity that names a client or project goes to that project's list,
      not to a standing catch-up task. Client emails and messages: the project's Client Communication task if it has one.
    - Reviewing a cut in Frame.io or Premiere for a project: that project's current Edit or Revisions task.

    ## Corrections

    """

    public static func ensureExists() {
        if !FileManager.default.fileExists(atPath: Paths.rulesFile.path) {
            try? FileManager.default.createDirectory(at: Paths.sharedDir, withIntermediateDirectories: true)
            try? starter.write(to: Paths.rulesFile, atomically: true, encoding: .utf8)
        }
    }

    public static func addCorrection(_ item: EntryRow, chosen: ClickTask) {
        ensureExists()
        var line = "- Correction \(item.day): \"\(item.description)\" (apps: \(item.apps.joined(separator: ", "))) belongs to \(chosen.name)"
        if !chosen.location.isEmpty { line += " [\(chosen.location)]" }
        if !item.taskName.isEmpty { line += ", not \(item.taskName)" }
        line += ".\n"
        if let h = try? FileHandle(forWritingTo: Paths.rulesFile) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        }
    }
}

public enum UsageLog {
    static func append(_ r: RunResult, at now: Double) {
        Files.appendLine([
            "at": now, "day": r.day, "model": r.model, "segments": r.segments, "posted": r.posted.count,
            "review": r.review.count, "tokens": r.usage.total,
        ], to: Paths.usageFile)
    }

    /// (runs, tokens) since `since`.
    public static func totals(since: Double) -> (runs: Int, tokens: Int) {
        let rows = Files.readLines(Paths.usageFile).filter { (($0["at"] as? NSNumber)?.doubleValue ?? 0) >= since }
        return (rows.count, rows.reduce(0) { $0 + (($1["tokens"] as? NSNumber)?.intValue ?? 0) })
    }
}
