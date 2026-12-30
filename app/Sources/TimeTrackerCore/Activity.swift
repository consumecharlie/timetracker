import Foundation

/// One line a recorder wrote: what was in front of you on one Mac at one moment.
public struct Sample {
    public var ts: Double
    public var machine: String
    public var app = ""
    public var bundle = ""
    public var title = ""
    public var url = ""
    public var idle: Double = 0
    public var locked = false
    public var event = "sample"
    /// Input since the previous line on this Mac (counts only). Applies to the stretch ending at `ts`.
    public var keys = 0
    public var clicks = 0
    public var scrolls = 0
    /// For "claude_prompt" events: the project folder, and the start of the prompt if allowed.
    public var folder = ""
    public var text = ""
    /// A call in progress on this Mac (Zoom, Google Meet, Teams, Slack huddle, FaceTime), even if its
    /// window isn't in front, and the call window's title when there is one.
    public var call = ""
    public var callTitle = ""
    /// Inside a Jump Desktop window: the remote Mac's front app and text from the top of its screen.
    public var remoteApp = ""
    public var remoteText = ""

    public init(ts: Double, machine: String, app: String = "", bundle: String = "", title: String = "",
                url: String = "", idle: Double = 0, locked: Bool = false, event: String = "sample",
                keys: Int = 0, clicks: Int = 0, scrolls: Int = 0) {
        self.ts = ts; self.machine = machine; self.app = app; self.bundle = bundle; self.title = title
        self.url = url; self.idle = idle; self.locked = locked; self.event = event
        self.keys = keys; self.clicks = clicks; self.scrolls = scrolls
    }
}

/// A stretch of attended time on one thing.
public struct PromptNote: Equatable {
    public var ts: Double
    public var label: String
}

public struct Segment: Equatable {
    public var start: Double
    public var end: Double
    public var machine: String
    public var app: String
    public var bundle: String
    public var title: String
    public var url: String
    public var keys = 0
    public var clicks = 0
    public var scrolls = 0
    /// Claude Code prompts typed during this stretch.
    public var prompts: [PromptNote] = []
    /// Text read from the top of a remote screen during this stretch (Jump Desktop).
    public var details: [String] = []
    /// What you've told TimeTracker about this conversation ("linked by Michael to project …").
    public var hint = ""

    public var duration: Double { end - start }
    var key: [String] { [machine, bundle, title, url] }

    public init(start: Double, end: Double, machine: String, app: String, bundle: String, title: String, url: String) {
        self.start = start; self.end = end; self.machine = machine; self.app = app; self.bundle = bundle
        self.title = title; self.url = url
    }

    /// A piece of this segment; input counts are shared out by time.
    func with(start: Double, end: Double) -> Segment {
        var s = self
        let share = duration > 0 ? (end - start) / duration : 1
        s.start = start
        s.end = end
        s.keys = Int((Double(keys) * share).rounded())
        s.clicks = Int((Double(clicks) * share).rounded())
        s.scrolls = Int((Double(scrolls) * share).rounded())
        s.prompts = prompts.filter { $0.ts >= start && $0.ts < end }
        return s
    }
}

/// Turns raw recorder samples from every Mac into one timeline of what you were attending to.
///
/// - A moment counts only if you touched that Mac recently (idleSeconds), or you were in a call or
///   watching a cut (longIdle*), and the screen wasn't locked. AI working on its own doesn't count.
/// - If two Macs both count at the same moment, the one you touched most recently wins.
public enum Activity {
    public static let slot: Double = 5
    public static let maxSampleSpan: Double = 45
    public static let minSegment: Double = 15

    public static func dayBounds(_ day: Date) -> (Double, Double) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        return (start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    /// Every machine's samples for `day`, plus machines whose file iCloud hasn't downloaded yet.
    public static func loadSamples(root: URL, day: Date) -> (samples: [Sample], pending: [String]) {
        let fm = FileManager.default
        let events = root.appendingPathComponent("events")
        guard let machines = try? fm.contentsOfDirectory(atPath: events.path) else { return ([], []) }
        let name = "\(Date.dayString(day)).jsonl"
        var samples: [Sample] = []
        var pending: [String] = []
        for machine in machines.sorted() where !machine.hasPrefix(".") {
            let dir = events.appendingPathComponent(machine)
            let file = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: file.path) {
                if fm.fileExists(atPath: dir.appendingPathComponent(".\(name).icloud").path) {
                    try? fm.startDownloadingUbiquitousItem(at: file)
                    pending.append(machine)
                }
                continue
            }
            for d in Files.readLines(file) {
                samples.append(Sample(
                    ts: (d["ts"] as? NSNumber)?.doubleValue ?? 0, machine: machine,
                    app: d["app"] as? String ?? "", bundle: d["bundle"] as? String ?? "",
                    title: d["title"] as? String ?? "", url: d["url"] as? String ?? "",
                    idle: (d["idle"] as? NSNumber)?.doubleValue ?? 0, locked: d["locked"] as? Bool ?? false,
                    event: d["event"] as? String ?? "sample",
                    keys: (d["keys"] as? NSNumber)?.intValue ?? 0, clicks: (d["clicks"] as? NSNumber)?.intValue ?? 0,
                    scrolls: (d["scrolls"] as? NSNumber)?.intValue ?? 0))
                samples[samples.count - 1].folder = d["folder"] as? String ?? ""
                samples[samples.count - 1].text = d["text"] as? String ?? ""
                samples[samples.count - 1].call = d["call"] as? String ?? ""
                samples[samples.count - 1].callTitle = d["callTitle"] as? String ?? ""
                samples[samples.count - 1].remoteApp = d["remoteApp"] as? String ?? ""
                samples[samples.count - 1].remoteText = d["remoteText"] as? String ?? ""
            }
        }
        samples.sort { ($0.machine, $0.ts) < ($1.machine, $1.ts) }
        return (samples, pending)
    }

    static func host(_ url: String) -> String {
        URLComponents(string: url)?.host?.lowercased() ?? ""
    }

    static func hostMatches(_ host: String, _ hosts: [String]) -> Bool {
        hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func idleLimit(_ s: Sample, _ cfg: AppConfig) -> Double {
        if cfg.longIdleBundles.contains(s.bundle) || hostMatches(host(s.url), cfg.longIdleHosts) {
            return cfg.longIdleSeconds
        }
        return cfg.idleSeconds
    }

    public static func isPrivate(bundle: String, url: String, _ cfg: AppConfig) -> Bool {
        cfg.privateBundles.contains(bundle) || hostMatches(host(url), cfg.privateHosts)
    }

    /// Merge every machine's samples into non-overlapping segments of attended time.
    public static func timeline(_ samples: [Sample], _ cfg: AppConfig) -> [Segment] {
        var byMachine: [String: [Sample]] = [:]
        // Claude Code prompts are notes about a moment, not a change of what's on screen.
        for s in samples where s.event != "claude_prompt" { byMachine[s.machine, default: []].append(s) }
        for k in byMachine.keys { byMachine[k]?.sort { $0.ts < $1.ts } }

        var best: [Int: (idle: Double, sample: Sample)] = [:]
        for rows in byMachine.values {
            for (i, s) in rows.enumerated() {
                if s.event != "sample" { continue }
                // In a call, the time is the meeting's: it counts without typing, with the call's
                // window behind others, and it beats whatever another Mac was showing.
                let inCall = !s.call.isEmpty
                if !inCall && (s.locked || isPrivate(bundle: s.bundle, url: s.url, cfg)) { continue }
                var shown = s
                if !inCall && !s.remoteApp.isEmpty {
                    shown.title = "\(s.title) › \(s.remoteApp)"   // "R&D › Premiere Pro"
                }
                if inCall {
                    shown.app = s.call
                    shown.bundle = "call:" + s.call
                    shown.title = s.callTitle.isEmpty ? "\(s.call) call" : s.callTitle
                    shown.url = ""
                }
                let next = i + 1 < rows.count ? rows[i + 1].ts : .infinity
                let end = min(next, s.ts + maxSampleSpan)
                let limit = inCall ? Double.infinity : idleLimit(s, cfg)
                let k0 = Int((s.ts / slot).rounded(.up)), k1 = Int((end / slot).rounded(.up))
                guard k1 > k0 else { continue }
                for k in k0..<k1 {
                    let idleNow = inCall ? 0 : s.idle + (Double(k) * slot - s.ts)
                    if idleNow >= limit { break }
                    if let cur = best[k], cur.idle <= idleNow { continue }
                    best[k] = (idleNow, shown)
                }
            }
        }

        var segments: [Segment] = []
        var prevK: Int? = nil
        for k in best.keys.sorted() {
            let s = best[k]!.sample
            let key = [s.machine, s.bundle, s.title, s.url]
            if let last = segments.last, prevK == k - 1, last.key == key {
                segments[segments.count - 1].end = Double(k + 1) * slot
            } else {
                segments.append(Segment(start: Double(k) * slot, end: Double(k + 1) * slot, machine: s.machine,
                                        app: s.app, bundle: s.bundle, title: s.title, url: s.url))
            }
            if !s.remoteText.isEmpty, !segments[segments.count - 1].details.contains(s.remoteText),
               segments[segments.count - 1].details.count < 3 {
                segments[segments.count - 1].details.append(s.remoteText)
            }
            prevK = k
        }
        attributeInput(&segments, byMachine)
        attributePrompts(&segments, samples)
        return foldFlickers(segments)
    }

    /// Put each Claude Code prompt on the stretch it was typed in (same Mac first, else any Mac).
    static func attributePrompts(_ segments: inout [Segment], _ samples: [Sample]) {
        for p in samples where p.event == "claude_prompt" {
            let label = p.text.isEmpty ? "in \(p.folder)" : "in \(p.folder): \"\(p.text)\""
            let near = { (seg: Segment) in seg.start - slot <= p.ts && p.ts < seg.end + slot }
            if let i = segments.firstIndex(where: { $0.machine == p.machine && near($0) }) ?? segments.firstIndex(where: near) {
                segments[i].prompts.append(PromptNote(ts: p.ts, label: label))
            }
        }
    }

    /// A line's counts cover the time since the previous line on that Mac, so they belong to
    /// whatever segment that Mac was showing just before the line was written.
    static func attributeInput(_ segments: inout [Segment], _ byMachine: [String: [Sample]]) {
        guard !segments.isEmpty else { return }
        for rows in byMachine.values {
            for s in rows where s.keys + s.clicks + s.scrolls > 0 {
                let t = s.ts - 1
                if let i = segments.firstIndex(where: { $0.machine == s.machine && $0.start <= t && t < $0.end + slot }) {
                    segments[i].keys += s.keys
                    segments[i].clicks += s.clicks
                    segments[i].scrolls += s.scrolls
                }
            }
        }
    }

    /// Fold sub-minSegment blips (an alt-tab through an app) into the segment before them.
    static func foldFlickers(_ segments: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for seg in segments {
            if let last = out.last, abs(last.end - seg.start) < 0.001,
               seg.duration < minSegment || last.key == seg.key {
                out[out.count - 1].end = seg.end
                out[out.count - 1].keys += seg.keys
                out[out.count - 1].clicks += seg.clicks
                out[out.count - 1].scrolls += seg.scrolls
                out[out.count - 1].prompts += seg.prompts
                for d in seg.details where !out[out.count - 1].details.contains(d) && out[out.count - 1].details.count < 3 {
                    out[out.count - 1].details.append(d)
                }
                continue
            }
            out.append(seg)
        }
        return out
    }

    /// Remove time already covered (existing ClickUp entries, time already dealt with).
    public static func subtract(_ segments: [Segment], _ taken: [(Double, Double)]) -> [Segment] {
        let taken = taken.sorted { $0.0 < $1.0 }
        var out: [Segment] = []
        for seg in segments {
            var pieces = [(seg.start, seg.end)]
            for (a, b) in taken {
                var next: [(Double, Double)] = []
                for (s, e) in pieces {
                    if b <= s || a >= e { next.append((s, e)); continue }
                    if s < a { next.append((s, a)) }
                    if b < e { next.append((b, e)) }
                }
                pieces = next
            }
            for (s, e) in pieces where e - s >= slot { out.append(seg.with(start: s, end: e)) }
        }
        return out
    }

    /// Recorded meetings replace whatever else the timeline showed for that time (including a call
    /// detected from the microphone), and count in full whether or not you were typing.
    public static func overlayMeetings(_ segments: [Segment], _ meetings: [Granola.Meeting], start: Double, end: Double) -> [Segment] {
        guard !meetings.isEmpty else { return segments }
        var out = subtract(segments, meetings.map { ($0.start, $0.end) })
        for m in meetings {
            let s = max(m.start, start), e = min(m.end, end)
            guard e - s >= slot else { continue }
            out.append(Segment(start: s, end: e, machine: "granola", app: "Meeting (Granola)",
                               bundle: "granola:\(m.id)", title: m.label, url: ""))
        }
        return out.sorted { $0.start < $1.start }
    }

    public static func clip(_ segments: [Segment], _ start: Double, _ end: Double) -> [Segment] {
        segments.compactMap {
            let s = max($0.start, start), e = min($0.end, end)
            return e > s ? $0.with(start: s, end: e) : nil
        }
    }

    /// Latest moment we trust every Mac's data to have arrived for. A Mac in use recently whose newest
    /// line is a few minutes old is probably still syncing; one that slept, locked or went quiet doesn't hold things up.
    public static func syncCutoff(_ samples: [Sample], now: Double, _ cfg: AppConfig) -> Double {
        var cutoff = now - cfg.settleMinutes * 60
        var last: [String: Sample] = [:]
        for s in samples where s.event != "claude_prompt" && (last[s.machine].map({ s.ts > $0.ts }) ?? true) {
            last[s.machine] = s
        }
        for s in last.values where s.event == "sample" && !s.locked && now - s.ts < 30 * 60 {
            cutoff = min(cutoff, s.ts)
        }
        return cutoff
    }

    public static func shortURL(_ url: String) -> String {
        guard !url.isEmpty else { return "" }
        guard let c = URLComponents(string: url) else { return String(url.prefix(120)) }
        var path = c.path
        if path.count > 90 { path = String(path.prefix(90)) + "…" }
        var out = (c.host ?? "") + path
        if let f = c.fragment, !f.isEmpty, f.count < 60 { out += "#" + f }
        return out
    }

    /// How hands-on a stretch was, from key/click/scroll counts per minute.
    public static func inputLevel(_ seg: Segment) -> String {
        let minutes = max(seg.duration / 60, 0.25)
        let k = Double(seg.keys) / minutes, c = Double(seg.clicks) / minutes, sc = Double(seg.scrolls) / minutes
        let level: String
        if k + c < 2 && sc < 5 { level = "passive" }          // watching, listening, reading without scrolling
        else if k >= 40 || c >= 15 { level = "heavy" }        // typing or hands-on editing
        else if k >= 10 || c >= 5 { level = "moderate" }
        else { level = "light" }                              // reading, scrolling, a few clicks
        return "\(level) (\(Int(k.rounded())) keys, \(Int(c.rounded())) clicks, \(Int(sc.rounded())) scrolls /min)"
    }

    /// What identifies "the thing you're on" inside an app: the window or page title, without the parts
    /// that change on their own (unread counts, "Edited", app-name suffixes).
    static func contextKey(_ seg: Segment) -> String {
        var t = seg.title.isEmpty ? Activity.shortURL(seg.url) : seg.title
        t = t.replacingOccurrences(of: #"\(\d+\)"#, with: "", options: .regularExpression)       // "Inbox (12)"
        t = t.replacingOccurrences(of: #"\s+[-–—|]\s+(Claude Code|Claude|Google Chrome|Safari|Slack|Gmail|Mimestream)\s*$"#,
                                   with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*[—-]\s*Edited$"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Stretches of one app: consecutive segments in the same app, with hops shorter than
    /// `minSeconds` folded into the stretch before them. Returned as index ranges into `segments`.
    public static func appRuns(_ segments: [Segment], minSeconds: Double, maxGap: Double = 120) -> [ClosedRange<Int>] {
        guard !segments.isEmpty else { return [] }
        struct Run { var lo: Int; var hi: Int; var bundle: String; var seconds: Double }
        var runs: [Run] = []
        for (i, seg) in segments.enumerated() {
            // A stretch is one app *and* one context in it: a Claude conversation, a browser page, a Slack
            // channel, a document. Switching Claude conversations about different projects is a switch.
            let id = (seg.bundle.isEmpty ? seg.app : seg.bundle) + "\u{1f}" + contextKey(seg)
            if var last = runs.last, last.bundle == id, seg.start - segments[last.hi].end <= maxGap {
                last.hi = i; last.seconds += seg.duration
                runs[runs.count - 1] = last
            } else {
                runs.append(Run(lo: i, hi: i, bundle: id, seconds: seg.duration))
            }
        }
        // Fold short hops into the run before them (if it's right there), then rejoin same-app neighbours.
        var out: [Run] = []
        for r in runs {
            if var last = out.last, segments[r.lo].start - segments[last.hi].end <= maxGap,
               r.seconds < minSeconds || last.bundle == r.bundle {
                last.hi = r.hi; last.seconds += r.seconds
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out.map { $0.lo...$0.hi }
    }

    /// The numbered segment list Claude reads, optionally divided into fixed app runs.
    public static func describe(_ segments: [Segment], runs: [ClosedRange<Int>]) -> String {
        let lines = describe(segments).components(separatedBy: "\n")
        var out: [String] = []
        for (n, r) in runs.enumerated() {
            let first = segments[r.lowerBound], last = segments[r.upperBound]
            let apps = Array(Set(segments[r].map { $0.app.isEmpty ? $0.bundle : $0.app })).sorted().joined(separator: ", ")
            out.append("## Run \(n + 1): \(fmtTime(first.start, seconds: true))–\(fmtTime(last.end, seconds: true)) (\(fmtDuration(last.end - first.start))), \(apps), segments \(r.lowerBound)–\(r.upperBound)")
            out += r.map { lines[$0] }
        }
        return out.joined(separator: "\n")
    }

    /// The numbered segment list Claude reads.
    public static func describe(_ segments: [Segment]) -> String {
        // Activity recorded before input counting existed has none; don't call that "passive".
        let hasInput = segments.contains { $0.keys + $0.clicks + $0.scrolls > 0 }
        return segments.enumerated().map { i, seg in
            var parts = ["[\(i)] \(fmtTime(seg.start, seconds: true))–\(fmtTime(seg.end, seconds: true)) (\(fmtDuration(seg.duration)))",
                         seg.app.isEmpty ? seg.bundle : seg.app, "machine=\(seg.machine)"]
            let title = String(seg.title.replacingOccurrences(of: "\n", with: " ").prefix(160))
            if !title.isEmpty { parts.append("title=\"\(title)\"") }
            if !seg.url.isEmpty { parts.append("url=\(shortURL(seg.url))") }
            if hasInput { parts.append("input=\(inputLevel(seg))") }
            if !seg.hint.isEmpty { parts.append("project=\"\(seg.hint)\"") }
            if !seg.details.isEmpty {
                parts.append("screen_text=\"\(String(seg.details.joined(separator: " / ").prefix(400)))\"")
            }
            if !seg.prompts.isEmpty {
                let shown = seg.prompts.prefix(4).map(\.label).joined(separator: "; ")
                parts.append("claude_code_prompts=[\(shown)\(seg.prompts.count > 4 ? "; +\(seg.prompts.count - 4) more" : "")]")
            }
            return parts.joined(separator: " | ")
        }.joined(separator: "\n")
    }
}
