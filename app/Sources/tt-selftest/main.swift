// Self-checks for the core logic. Run with: swift run tt-selftest
import Foundation
import TimeTrackerCore

var failures = 0
func check(_ cond: Bool, _ name: String) {
    print((cond ? "ok   " : "FAIL ") + name)
    if !cond { failures += 1 }
}

let cfg = AppConfig()
let t0 = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!.timeIntervalSince1970
func busy(_ m: String, _ from: Double, _ to: Double, _ app: String, _ title: String, bundle: String? = nil) -> [Sample] {
    stride(from: t0 + from * 60, to: t0 + to * 60, by: 5).map {
        Sample(ts: $0, machine: m, app: app, bundle: bundle ?? app, title: title, idle: 1)
    }
}
func idleAfter(_ m: String, _ from: Double, _ to: Double, _ app: String, bundle: String? = nil) -> [Sample] {
    stride(from: t0 + from * 60, to: t0 + to * 60, by: 30).map {
        Sample(ts: $0, machine: m, app: app, bundle: bundle ?? app, title: "", idle: $0 - (t0 + from * 60))
    }
}
func total(_ segs: [Segment]) -> Double { segs.reduce(0) { $0 + $1.duration } }

// Idle time stops counting after the allowance
let idle = Activity.timeline(busy("a", 0, 10, "Mail", "Inbox") + idleAfter("a", 10, 40, "Mail"), cfg)
check(total(idle) >= 12 * 60 && total(idle) <= 13.5 * 60, "idle time doesn't count")

// Calls count without input
let call = Activity.timeline(busy("a", 0, 1, "zoom", "Zoom", bundle: "us.zoom.xos") + idleAfter("a", 1, 25, "zoom", bundle: "us.zoom.xos"), cfg)
check(total(call) >= 24 * 60, "meetings count without input")

// The Mac you touched last wins
let two = Activity.timeline(idleAfter("office", 0, 10, "Slack") + busy("laptop", 0, 10, "Premiere", "Goldie"), cfg)
check(two.filter { $0.machine == "laptop" }.reduce(0) { $0 + $1.duration } >= 9.5 * 60, "most recently touched Mac wins")

// Short blips fold into the surrounding work
let flick = Activity.timeline(busy("a", 0, 5, "Premiere", "Edit") + busy("a", 5, 5.1, "Slack", "dm") + busy("a", 5.1, 10, "Premiere", "Edit"), cfg)
check(flick.count == 1, "flickers fold into one segment")

// Input counts land on the right stretch and set its level
var typed = busy("a", 0, 5, "Premiere", "Edit")
for i in typed.indices where i % 6 == 5 { typed[i].keys = 30; typed[i].clicks = 6 }  // ~60 keys, 12 clicks a minute
let watched = idleAfter("a", 5, 10, "Frame.io", bundle: "frame")
let roles = Activity.timeline(typed + watched, cfg)
check(roles.count == 2 && Activity.inputLevel(roles[0]).hasPrefix("heavy") && Activity.inputLevel(roles[1]).hasPrefix("passive"),
      "input level separates hands-on work from watching")
check(!Activity.describe(Activity.timeline(busy("a", 0, 5, "Mail", "Inbox"), cfg)).contains("input="),
      "no input level shown for activity recorded without counts")

// Claude Code prompts land on the stretch they were typed in and reach Claude's view
var withPrompt = busy("a", 0, 10, "Ghostty", "~/Claude/NGTL Runner")
var prompt = Sample(ts: t0 + 4 * 60, machine: "a", event: "claude_prompt")
prompt.folder = "NGTL Runner"; prompt.text = "Tighten the second interview bite"
withPrompt.append(prompt)
withPrompt.sort { $0.ts < $1.ts }
let promptSegs = Activity.timeline(withPrompt, cfg)
check(promptSegs.count == 1 && promptSegs[0].prompts.count == 1
      && Activity.describe(promptSegs).contains("claude_code_prompts=[in NGTL Runner: \"Tighten"),
      "Claude Code prompts are attached to the right stretch")

// A call counts the whole time, with no typing and another app in front, and wins over other Macs
var callRows = idleAfter("office", 0, 30, "Google Chrome", bundle: "com.google.Chrome")
for i in callRows.indices { callRows[i].call = "Zoom"; callRows[i].callTitle = "Zoom Meeting" }
let callSegs = Activity.timeline(callRows + busy("laptop", 10, 12, "Mail", "Inbox"), cfg)
check(total(callSegs) >= 29.5 * 60 && callSegs.allSatisfy { $0.app == "Zoom" },
      "a call counts for its whole length, even muted and behind other windows")

// A recorded Granola meeting replaces what else was on screen and counts in full
let mtgSegs = Activity.overlayMeetings(Activity.timeline(busy("a", 0, 10, "Slack", "dm") + idleAfter("a", 10, 40, "Chrome"), cfg),
    [Granola.Meeting(id: "m1", title: "Coupa <> Consume Introduction", start: t0 + 300, end: t0 + 1980,
                     attendees: ["Hannah Cho (coupa.com)"], organiser: "")], start: t0, end: t0 + 3600)
let mtgTime = mtgSegs.filter { $0.app == "Meeting (Granola)" }.reduce(0) { $0 + $1.duration }
check(abs(mtgTime - 1680) < 1 && mtgSegs.filter { $0.app == "Slack" }.allSatisfy { $0.end <= t0 + 300 }
      && Activity.describe(mtgSegs).contains("Coupa <> Consume Introduction — with Hannah Cho (coupa.com)"),
      "a Granola meeting gets its real length, its name and its people")

// Jump Desktop: the remote app and screen text become the stretch's context
var jump = busy("a", 0, 6, "Jump Desktop", "R&D", bundle: "com.p5sys.jump.mac.viewer")
for i in jump.indices { jump[i].remoteApp = "Adobe Premiere Pro"; jump[i].remoteText = "Goldie_Bri_Spinoffs_v3.prproj" }
let jumpSegs = Activity.timeline(jump, cfg)
check(jumpSegs.count == 1 && jumpSegs[0].title == "R&D › Adobe Premiere Pro"
      && Activity.describe(jumpSegs).contains("screen_text=\"Goldie_Bri_Spinoffs_v3.prproj\""),
      "a Jump Desktop session shows the remote app and what's on its screen")

// Subtract existing entries
let sub = Activity.subtract([Segment(start: 0, end: 600, machine: "m", app: "a", bundle: "b", title: "t", url: "")], [(100, 200), (500, 700)])
check(sub.map { [$0.start, $0.end] } == [[0, 100], [200, 500]], "subtract removes covered time")

// Validation fills gaps and drops unknown tasks
let cat = Catalog(builtDay: "", tasks: ["t1": ClickTask(id: "t1", name: "Morning Catch Up")])
let blocks = Classifier.validate([
    ["first_segment": 0, "last_segment": 1, "kind": "task", "task_id": "t1", "confidence": 0.9, "description": "", "reason": ""],
    ["first_segment": 3, "last_segment": 4, "kind": "task", "task_id": "nope", "confidence": 0.9, "description": "", "reason": ""],
], count: 6, catalog: cat)
check(blocks.map { "\($0.first)-\($0.last)-\($0.kind)" } == ["0-1-task", "2-2-unclear", "3-4-unclear", "5-5-unclear"],
      "validate fills gaps and rejects unknown tasks")

// App runs: a switch to another app for a while starts a new run; a quick hop doesn't
let runSegs = Activity.timeline(busy("a", 0, 10, "Premiere", "Edit", bundle: "pp") + busy("a", 10, 10.5, "Slack", "dm", bundle: "sl")
    + busy("a", 10.5, 20, "Premiere", "Edit", bundle: "pp") + busy("a", 20, 30, "Mail", "Inbox", bundle: "ml"), cfg)
let runs = Activity.appRuns(runSegs, minSeconds: 120)
check(runs.count == 2 && runSegs[runs[0].lowerBound].bundle == "pp" && runSegs[runs[1].lowerBound].bundle == "ml",
      "app runs split at real switches and ignore quick hops (\(runs.count) runs)")

// Switching Claude conversations about different projects is a switch, even in the same app
let convSegs = Activity.timeline(busy("a", 0, 10, "Claude", "Goldie spinoff revisions - Claude", bundle: "com.anthropic.claudefordesktop")
    + busy("a", 10, 10.5, "Claude", "Inbox triage - Claude", bundle: "com.anthropic.claudefordesktop")
    + busy("a", 10.5, 20, "Claude", "Manhattan LED wall test - Claude", bundle: "com.anthropic.claudefordesktop"), cfg)
let convRuns = Activity.appRuns(convSegs, minSeconds: 120)
check(convRuns.count == 2, "separate Claude conversations become separate stretches (\(convRuns.count))")

// Project rules: review tasks aren't for your own work; linked conversations decide the project;
// remote sessions next to project work take its project.
let projCat = Catalog(builtDay: "", tasks: [
    "rev": ClickTask(id: "rev", name: "Post-Production Review", list: "Goldie Bri", listID: "L1"),
    "ed1": ClickTask(id: "ed1", name: "Edit V1", list: "Goldie Bri", status: "in progress", listID: "L1"),
    "pm": ClickTask(id: "pm", name: "Project Management", list: "Goldie Bri", listID: "L1"),
    "auto": ClickTask(id: "auto", name: "Automating", list: "Michael", folder: "", space: "Time Tracking", listID: "L9"),
])
var claudeSeg = Segment(start: t0, end: t0 + 600, machine: "a", app: "Claude", bundle: "com.anthropic.claudefordesktop",
                        title: "Goldie spinoffs - Claude", url: "https://claude.ai/chat/1234abcd-0000-0000-0000-000000000000")
let jumpSeg = Segment(start: t0 + 660, end: t0 + 1500, machine: "a", app: "Jump Desktop", bundle: "com.p5sys.jump.mac.viewer.web",
                      title: "R&D", url: "")
let reviewed = Projects.applyRules([Block(first: 0, last: 0, kind: "task", taskID: "rev", confidence: 0.9, description: "", reason: "")],
                                   [claudeSeg], catalog: projCat, memory: [:], cfg: cfg)
check(reviewed[0].taskID == "ed1", "reviewing your own Claude output goes to the production task, not a review task")
let link = ContextAssignment(key: "claude-chat:1234abcd-0000-0000-0000-000000000000", label: "Goldie spinoffs", listID: "L1",
                             listName: "Goldie Bri", taskID: "ed1", taskName: "Edit V1", updatedAt: 0, source: "you")
let linked = Projects.applyRules([Block(first: 0, last: 0, kind: "task", taskID: "auto", confidence: 0.6, description: "", reason: ""),
                                  Block(first: 1, last: 1, kind: "task", taskID: "auto", confidence: 0.5, description: "", reason: "")],
                                 [claudeSeg, jumpSeg], catalog: projCat, memory: [link.key: link], cfg: cfg)
check(linked[0].taskID == "ed1" && linked[1].taskID == "ed1",
      "a linked conversation decides the project, and the Jump session next to it follows")
_ = claudeSeg; claudeSeg.title = ""

// Task search is forgiving
let searchCat = Catalog(builtDay: "", tasks: [
    "pp": ClickTask(id: "pp", name: "Pre-Production Review", list: "CallRail NextGen TL", folder: "CallRail"),
    "ed": ClickTask(id: "ed", name: "Edits V1", list: "CallRail NextGen TL", folder: "CallRail", seconds: 900),
    "x": ClickTask(id: "x", name: "Pre-Production Review", list: "Goldie Spot", folder: "Goldie"),
])
check(searchCat.search("pre-production review callrail ngtl").first?.id == "pp", "search finds tasks by abbreviation and hyphenated words")
check(searchCat.search("preproduction ngtl").first?.id == "pp", "search ignores hyphens")

// End to end with a fake ClickUp and a fake Claude
final class FakeClickUp: ClickUpAPI {
    var existing: [TimeEntry] = []
    var created: [(String, Double, Double)] = []
    var deleted: [String] = []
    var updated: [(String, String)] = []
    func updateTimeEntry(_ id: String, taskID: String, billable: Bool) async throws { updated.append((id, taskID)) }
    func timeEntries(start: Double, end: Double) async throws -> [TimeEntry] { existing }
    func createTimeEntry(taskID: String, start: Double, duration: Double, description: String, billable: Bool, tag: String?) async throws -> String {
        created.append((taskID, start, duration)); return "\(created.count)"
    }
    func deleteTimeEntry(_ id: String) async throws { deleted.append(id) }
}

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tt-selftest-\(UUID().uuidString)")
setenv("TT_SHARED_DIR", tmp.appendingPathComponent("shared").path, 1)
setenv("TT_LOCAL_DIR", tmp.appendingPathComponent("local").path, 1)  // never touch the real settings
func writeMachine(_ m: String, _ rows: [Sample]) {
    let file = Paths.eventsDir.appendingPathComponent(m).appendingPathComponent("\(Date.dayString(Date(timeIntervalSince1970: t0))).jsonl")
    for s in rows {
        Files.appendLine(["ts": s.ts, "app": s.app, "bundle": s.bundle, "title": s.title, "url": s.url, "idle": s.idle, "locked": false], to: file)
    }
}
writeMachine("office", busy("office", 0, 20, "Mail", "Inbox") + busy("office", 20, 50, "Premiere", "Goldie"))
let tasks = Catalog(builtDay: "", tasks: ["mc": ClickTask(id: "mc", name: "Morning Catch Up", billable: true),
                                          "ed": ClickTask(id: "ed", name: "Edit V1", billable: true)])
let fake: ClassifyFn = { segs, cat, _, _ in
    let raw: [[String: Any]] = segs.enumerated().map { i, s in
        ["first_segment": i, "last_segment": i, "kind": "task", "task_id": s.app == "Mail" ? "mc" : "ed",
         "confidence": s.app == "Mail" ? 0.95 : 0.6, "description": s.title, "reason": "test"]
    }
    return (Classifier.validate(raw, count: segs.count, catalog: cat), Usage())
}

let sem = DispatchSemaphore(value: 0)
Task {
    defer { sem.signal() }
    do {
        let cu = FakeClickUp()
        let day = Date(timeIntervalSince1970: t0)
        // Dry run: compares with hand-logged entries, posts nothing
        cu.existing = [TimeEntry(id: "x", taskID: "mc", taskName: "Morning Catch Up", start: t0, end: t0 + 1200),
                       TimeEntry(id: "y", taskID: "cc", taskName: "Client Communication", start: t0 + 1200, end: t0 + 3000)]
        let dry = try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: tasks, model: "opus", dryRun: true,
                                               now: t0 + 7200, classify: fake)
        check(cu.created.isEmpty, "dry run posts nothing")
        let pct = dry.accuracy.map { $0.agree / $0.total } ?? 0
        check(pct > 0.35 && pct < 0.45, "dry run scores against your entries (\(Int(pct * 100))%)")

        // Real run: confident entry posts, unsure one goes to review, second run finds nothing new
        cu.existing = []
        let run = try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: tasks, model: "opus", dryRun: false,
                                               now: t0 + 7200, classify: fake)
        check(run.posted.count == 1 && run.review.count == 1, "posts confident, queues unsure")
        check(cu.created.first?.0 == "mc" && abs((cu.created.first?.2 ?? 0) - 1200) <= 10, "posted entry has the right task and length")
        check(ReviewQueue.all().count == 1, "review item saved to the shared folder")
        let again = try await Matcher.processDay(day, cfg: cfg, clickUp: cu, catalog: tasks, model: "opus", dryRun: false,
                                                 now: t0 + 9000, classify: { _, _, _, _ in fatalError("classified twice") })
        check(again.segments == 0 && cu.created.count == 1, "no duplicates on the next run")

        // Stopping the timer: the block is split and posted, unsure entries flagged, a real-task timer
        // inside the block left alone, the placeholder entry replaced.
        var timerCfg = cfg
        timerCfg.splitByApp = false
        let tcu = FakeClickUp()
        tcu.existing = [TimeEntry(id: "ph", taskID: timerCfg.placeholderTaskID, taskName: "Sorting", start: t0, end: t0 + 3000),
                        TimeEntry(id: "mtg", taskID: "mt", taskName: "Client Meetings", start: t0 + 1200, end: t0 + 1500)]
        let sort = try await Matcher.sortBlock(start: t0, end: t0 + 3000, placeholderEntryID: "ph", cfg: timerCfg, clickUp: tcu,
                                               catalog: tasks, model: "opus", now: t0 + 3100, classify: fake)
        let postedTime = sort.posted.reduce(0) { $0 + ($1.end - $1.start) }
        check(sort.posted.count >= 2 && tcu.deleted == ["ph"], "stopping posts the block and replaces the placeholder")
        check(postedTime <= 2700 + 60, "a timer you ran on a real task inside the block isn't double-counted")
        check(sort.posted.contains { $0.taskID == "ed" && $0.flagged == true } && sort.posted.contains { $0.taskID == "mc" && $0.flagged == false },
              "unsure entries are posted and flagged for review; sure ones aren't")
        check(Matcher.flaggedRows().contains { $0.taskID == "ed" }, "flagged entries show up for the end-of-day review")

        // An empty block keeps the placeholder (nothing is lost)
        let empty = try await Matcher.sortBlock(start: t0 + 86400 * 3, end: t0 + 86400 * 3 + 600, placeholderEntryID: "ph2",
                                                cfg: timerCfg, clickUp: tcu, catalog: tasks, model: "opus", classify: fake)
        check(empty.keptPlaceholder && !tcu.deleted.contains("ph2"), "a block with no activity stays on the placeholder")
    } catch {
        check(false, "end to end threw \(error)")
    }
}
sem.wait()
try? FileManager.default.removeItem(at: tmp)
print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
