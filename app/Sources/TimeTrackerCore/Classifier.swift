import Foundation

public struct Block {
    public var first: Int
    public var last: Int
    public var kind: String          // task, non_work, unclear
    public var taskID: String
    public var confidence: Double
    public var description: String
    public var reason: String
    public init(first: Int, last: Int, kind: String, taskID: String, confidence: Double, description: String, reason: String) {
        self.first = first; self.last = last; self.kind = kind; self.taskID = taskID
        self.confidence = confidence; self.description = description; self.reason = reason
    }
}

public struct Usage: Codable {
    public var inputTokens = 0
    public var cacheWriteTokens = 0
    public var cacheReadTokens = 0
    public var outputTokens = 0
    public var total: Int { inputTokens + cacheWriteTokens + cacheReadTokens + outputTokens }
    public init() {}
}

public struct ClassifierError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Asks Claude, through Claude Code signed in to your Claude account, which task each stretch belongs to.
/// Using Claude Code means it runs on your Claude plan instead of API billing.
public enum Classifier {
    public static let system = """
    You turn a computer activity log into ClickUp time entries for Michael at Consume Media, \
    a video production company. The goal is an honest record of where Michael's own attention went: \
    reading, writing, reviewing, editing, meeting. Time only appears in the log when he was actively \
    using a Mac, so every segment is his time.

    You get:
    - A numbered list of activity segments (time range, app, window title, URL, which Mac).
    - The ClickUp tasks the time can go to, with how much Michael has used each recently.
    - Michael's own rules and past corrections. Follow them over your own judgment.
    - Entries already logged today, for context.

    Each segment also has an input level (keys, clicks and scrolls per minute; counts only). \
    Use it to tell what Michael was doing in an app, not just which app.

    Jump Desktop segments are Michael controlling a shared edit Mac remotely. The title is "machine › the app \
    in front on that Mac", and screen_text is text read from the top of the remote screen (window titles: \
    Premiere or After Effects project names, Claude conversation names, Frame.io pages). Use them to find the \
    project and whether he was doing, reviewing or managing. Only when there's no such clue is it general \
    edit-Mac upkeep (IT Support).

    Segments whose app is "Meeting (Granola)" are meetings Michael recorded in Granola: the title is the \
    calendar event's name and the people in it with their email domains, and the times are when he was \
    actually in it. Treat each as one meeting entry. People from consume-media.com only means an internal \
    meeting; any other domain points at that client or prospect: use that project's meeting or client \
    communication task when one exists, otherwise Client Meetings.

    Segments whose app is a call (Zoom, Google Meet, Microsoft Teams, Slack huddle, FaceTime) are \
    meetings Michael was in, even if other windows were in front; the title is the call window's title \
    when there is one. A call is managing: use the meeting tasks (Client Meetings or a project's client \
    meeting task when it's with a client, Internal Meetings when it's only Consume people). If the \
    meeting's name or people point at a client, project or prospect, use that project's meeting task.

    When a segment has project="linked by Michael to project X, task Y", Michael has told you which project \
    that conversation is for: use that project, and that task unless the activity clearly moved to another \
    stage of the same project. Time spent in a project's conversation goes to the project's hands-on task \
    for the current stage (Edit V1, Post-Production Revisions, Color Correction, Animatic…), not to Project \
    Management or a review task.
    Claude work belongs to whatever it's about. Each Claude conversation or Claude Code session is usually \
    about one project or activity: use its title (the conversation or session name), the prompts and project \
    folder, and what Michael had open around it to find the project, and pick that project's task. \
    Automating is only for building Consume Media's own internal tools, scripts, skills and automations \
    (TimeTracker itself, n8n workflows, internal Claude skills), never for Claude work on a client project.

    Some segments list claude_code_prompts: prompts Michael typed into Claude Code during that stretch, \
    with the project folder it ran in and, when available, the start of the prompt. These are strong \
    evidence of which project he was working on: the folder name usually names the client, project or \
    internal tool. Prompting Claude to build or change a deliverable is doing the work on that project; \
    prompting about Consume's own tools and automations is Automating. In the Claude desktop app the \
    title is the conversation name, which often names the project too.

    # Doing, reviewing or managing
    Most projects have separate tasks for making something, reviewing it and running the project. \
    Decide which of the three the activity was before you pick a task.
    - Doing: Michael is making the deliverable himself. Sustained hands-on work in a creative tool \
    (Premiere, After Effects, Descript, Figma, Photoshop, DaVinci, a script doc) with moderate or heavy \
    input for several minutes. Goes to the production task for that stage: Edit V1, Post-Production \
    Revisions Round 1/2, Color Correction & Grading, Out of Scope Revisions, etc.
    - Reviewing: ONLY when Michael is looking at work someone else on the team made, to give them \
    feedback. Checking or reading output from his own Claude session, Claude Code run or his own edit is \
    doing the work, never reviewing: it goes to the production task, not a review task.
    - (Signs of reviewing:) watching or reading someone else's work to give feedback. Passive or light \
    input while a cut plays or a design/storyboard is open, Frame.io review pages, leaving comments. \
    Goes to review tasks: Design Review, Post-Production Review, Gen AI Review, Pre-Production Review. \
    A short look at a project file while messaging about it is managing, not reviewing.
    - Managing: coordinating, not making. Slack, Messages, email, ClickUp task updates, calendars, calls. \
    Goes to Project Management or Client Communication for that project when it's clearly about one \
    project, to meeting tasks for calls, and otherwise to a standing catch-up task.
    When the evidence doesn't separate these (for example an editing app open with light input), \
    lower your confidence rather than guess.

    # Grouping
    When the activity comes divided into app runs, the grouping is already decided (one block per run) \
    and only the task choice is yours; the rest of this section applies when it isn't.
    Group consecutive segments into blocks of one coherent activity and pick a task for each block.
    - A block is a contiguous run of segments, given as first_segment..last_segment (inclusive). \
    Blocks must not overlap and must be in order. Every segment belongs to exactly one block.
    - Start a new block when the activity really changes: a different project, or a switch between \
    doing, reviewing and managing. A clear few-minute stretch on one project (replying to a client \
    thread, checking a cut) is its own block. Don't merge different activities just to make longer \
    entries; Michael's own timers are often left running too long, so his past entries are not a guide \
    to how finely to split.
    - Brief detours (under about a minute, like a glance at Slack in the middle of an edit) stay \
    inside the surrounding block.
    - Messages and notifications that aren't about one identifiable project go to a standing catch-up \
    task (Slack Response / Catch Up, ClickUp Response / Catch Up, or Morning Catch Up early in the day). \
    When a stretch of messaging is clearly about one project, it goes to that project's Project \
    Management or Client Communication task instead.
    - Use specific project tasks when the evidence points at a project (client name, project name, \
    Frame.io review, a project's ClickUp list, an email thread with that client). \
    Many projects have tasks with the same name (e.g. "Edit V1"); choose by the project location, not just the name.
    - Use Michael's standing tasks for general activity: catch-up, internal meetings, automating, admin. \
    Lean on what he has used most for similar activity.

    # Output
    - kind = "non_work" for clearly personal activity (shopping, personal social media, news). \
    kind = "unclear" when you can't tell what it was for. Otherwise kind = "task" with a task_id \
    copied exactly from the list.
    - confidence (0 to 1) is how likely Michael would agree with the task you picked. Be calibrated: \
    0.9+ only when the log names the project or the activity unmistakably matches a standing task.
    - description: under 12 words, what he was doing, e.g. "Reviewed Goldie V1 cut in Frame.io".
    - reason: one short sentence on the evidence, naming whether it was doing, reviewing or managing.
    """

    public static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "blocks": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "first_segment": ["type": "integer"],
                        "last_segment": ["type": "integer"],
                        "kind": ["type": "string", "enum": ["task", "non_work", "unclear"]],
                        "task_id": ["type": "string"],
                        "confidence": ["type": "number"],
                        "description": ["type": "string"],
                        "reason": ["type": "string"],
                    ],
                    "required": ["first_segment", "last_segment", "kind", "task_id", "confidence", "description", "reason"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["blocks"],
        "additionalProperties": false,
    ]

    public static let commonPaths = ["~/.local/bin/claude", "~/.claude/local/claude",
                                     "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]

    public static func findClaude(_ cfg: AppConfig) -> String? {
        let candidates = (cfg.claudePath.isEmpty ? [] : [cfg.claudePath]) + commonPaths
        for c in candidates {
            let path = (c as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    public static func classify(_ segments: [Segment], catalog: Catalog, rules: String, context: String,
                                cfg: AppConfig, model: String, runs: [ClosedRange<Int>]? = nil) throws -> ([Block], Usage) {
        if segments.isEmpty { return ([], Usage()) }
        guard let claude = findClaude(cfg) else {
            throw ClassifierError(message: "Claude Code isn't installed on this Mac. See Settings › Accounts.")
        }
        let systemText = system + "\n# ClickUp tasks\n" + catalog.describe()
            + "\n\n# Michael's rules and corrections\n" + (rules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none yet)" : rules)
        var userText = "# Already logged today\n" + (context.isEmpty ? "(nothing yet)" : context)
        if let runs {
            userText += "\n\n# Activity, divided into app runs\n" + Activity.describe(segments, runs: runs)
                + "\n\nThe grouping is already decided: each run is one entry. Return exactly one block per run, with "
                + "first_segment and last_segment equal to that run's first and last segment, in order. Pick the task for "
                + "each run on its own evidence; neighbouring runs may share a task."
        } else {
            userText += "\n\n# Activity segments\n" + Activity.describe(segments)
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tt-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let promptFile = tmp.appendingPathComponent("system.md")
        try systemText.write(to: promptFile, atomically: true, encoding: .utf8)
        let schemaJSON = String(data: try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]), encoding: .utf8)!

        var env = ProcessInfo.processInfo.environment
        // An API key would win over your Claude login and bill the API instead.
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        env.removeValue(forKey: "ANTHROPIC_AUTH_TOKEN")
        if let token = Keychain.get(Keychain.claudeToken) { env["CLAUDE_CODE_OAUTH_TOKEN"] = token }
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/usr/local/bin:/opt/homebrew/bin:" + ("~/.local/bin" as NSString).expandingTildeInPath

        let result = try run(claude, [
            "-p", "Turn the activity segments below into time-entry blocks. Reply only with the structured output.",
            "--output-format", "json",
            "--json-schema", schemaJSON,
            "--system-prompt-file", promptFile.path,
            "--model", model,
            "--tools", "",
            "--strict-mcp-config",
            "--setting-sources", "user",
            "--max-turns", "5",
        ], stdin: userText, cwd: tmp, env: env, timeout: 900)

        guard let out = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any] else {
            let err = String(data: result.stderr, encoding: .utf8) ?? ""
            throw ClassifierError(message: "Claude Code failed (exit \(result.status)): \(err.suffix(800))")
        }
        guard result.status == 0, (out["is_error"] as? Bool) != true,
              let structured = out["structured_output"] as? [String: Any],
              let raw = structured["blocks"] as? [[String: Any]] else {
            throw ClassifierError(message: "Claude Code didn't return entries: \(String(describing: out["result"] ?? "").suffix(800))")
        }
        var usage = Usage()
        if let u = out["usage"] as? [String: Any] {
            usage.inputTokens = (u["input_tokens"] as? NSNumber)?.intValue ?? 0
            usage.cacheWriteTokens = (u["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0
            usage.cacheReadTokens = (u["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
            usage.outputTokens = (u["output_tokens"] as? NSNumber)?.intValue ?? 0
        }
        return (validate(raw, count: segments.count, catalog: catalog), usage)
    }

    /// Keep blocks that make sense; anything Claude skipped or mangled becomes "unclear".
    public static func validate(_ raw: [[String: Any]], count n: Int, catalog: Catalog) -> [Block] {
        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        func unclear(_ a: Int, _ b: Int) -> Block {
            Block(first: a, last: b, kind: "unclear", taskID: "", confidence: 0,
                  description: "Unassigned activity", reason: "Not assigned by the model")
        }
        var blocks: [Block] = []
        var coveredTo = -1
        for r in raw.sorted(by: { int($0["first_segment"]) < int($1["first_segment"]) }) {
            let first = max(int(r["first_segment"]), coveredTo + 1)
            let last = min(int(r["last_segment"]), n - 1)
            if first > last { continue }
            if first > coveredTo + 1 { blocks.append(unclear(coveredTo + 1, first - 1)) }
            var kind = r["kind"] as? String ?? "unclear"
            var taskID = r["task_id"] as? String ?? ""
            if kind == "task" && catalog.tasks[taskID] == nil { kind = "unclear"; taskID = "" }
            let conf = min(1, max(0, (r["confidence"] as? NSNumber)?.doubleValue ?? 0))
            blocks.append(Block(first: first, last: last, kind: kind, taskID: taskID, confidence: conf,
                                description: (r["description"] as? String ?? "").trimmingCharacters(in: .whitespaces),
                                reason: (r["reason"] as? String ?? "").trimmingCharacters(in: .whitespaces)))
            coveredTo = last
        }
        if coveredTo < n - 1 { blocks.append(unclear(coveredTo + 1, n - 1)) }
        return blocks
    }

    struct ProcessResult { var status: Int32; var stdout: Data; var stderr: Data }

    static func run(_ path: String, _ args: [String], stdin: String, cwd: URL, env: [String: String],
                    timeout: TimeInterval) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        try p.run()

        var out = Data(), err = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { out = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { err = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        inPipe.fileHandleForWriting.write(Data(stdin.utf8))
        try? inPipe.fileHandleForWriting.close()

        if group.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            throw ClassifierError(message: "Claude Code took longer than \(Int(timeout / 60)) minutes.")
        }
        p.waitUntilExit()
        return ProcessResult(status: p.terminationStatus, stdout: out, stderr: err)
    }
}
