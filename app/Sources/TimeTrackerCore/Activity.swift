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

    public init(ts: Double, machine: String, app: String = "", bundle: String = "", title: String = "",
                url: String = "", idle: Double = 0, locked: Bool = false, event: String = "sample") {
        self.ts = ts; self.machine = machine; self.app = app; self.bundle = bundle; self.title = title
        self.url = url; self.idle = idle; self.locked = locked; self.event = event
    }
}

/// A stretch of attended time on one thing.
public struct Segment: Equatable {
    public var start: Double
    public var end: Double
    public var machine: String
    public var app: String
    public var bundle: String
    public var title: String
    public var url: String

    public var duration: Double { end - start }
    var key: [String] { [machine, bundle, title, url] }

    public init(start: Double, end: Double, machine: String, app: String, bundle: String, title: String, url: String) {
        self.start = start; self.end = end; self.machine = machine; self.app = app; self.bundle = bundle
        self.title = title; self.url = url
    }

    func with(start: Double, end: Double) -> Segment {
        var s = self
        s.start = start
        s.end = end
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
                    event: d["event"] as? String ?? "sample"))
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
        for s in samples { byMachine[s.machine, default: []].append(s) }

        var best: [Int: (idle: Double, sample: Sample)] = [:]
        for rows in byMachine.values {
            for (i, s) in rows.enumerated() {
                if s.event != "sample" || s.locked || isPrivate(bundle: s.bundle, url: s.url, cfg) { continue }
                let next = i + 1 < rows.count ? rows[i + 1].ts : .infinity
                let end = min(next, s.ts + maxSampleSpan)
                let limit = idleLimit(s, cfg)
                let k0 = Int((s.ts / slot).rounded(.up)), k1 = Int((end / slot).rounded(.up))
                guard k1 > k0 else { continue }
                for k in k0..<k1 {
                    let idleNow = s.idle + (Double(k) * slot - s.ts)
                    if idleNow >= limit { break }
                    if let cur = best[k], cur.idle <= idleNow { continue }
                    best[k] = (idleNow, s)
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
            prevK = k
        }
        return foldFlickers(segments)
    }

    /// Fold sub-minSegment blips (an alt-tab through an app) into the segment before them.
    static func foldFlickers(_ segments: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for seg in segments {
            if let last = out.last, abs(last.end - seg.start) < 0.001,
               seg.duration < minSegment || last.key == seg.key {
                out[out.count - 1].end = seg.end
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
        for s in samples where last[s.machine].map({ s.ts > $0.ts }) ?? true { last[s.machine] = s }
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

    /// The numbered segment list Claude reads.
    public static func describe(_ segments: [Segment]) -> String {
        segments.enumerated().map { i, seg in
            var parts = ["[\(i)] \(fmtTime(seg.start, seconds: true))–\(fmtTime(seg.end, seconds: true)) (\(fmtDuration(seg.duration)))",
                         seg.app.isEmpty ? seg.bundle : seg.app, "machine=\(seg.machine)"]
            let title = String(seg.title.replacingOccurrences(of: "\n", with: " ").prefix(160))
            if !title.isEmpty { parts.append("title=\"\(title)\"") }
            if !seg.url.isEmpty { parts.append("url=\(shortURL(seg.url))") }
            return parts.joined(separator: " | ")
        }.joined(separator: "\n")
    }
}
