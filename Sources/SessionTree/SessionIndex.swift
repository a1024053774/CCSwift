import AppKit

/// One Code session as the panel shows it.
struct SessionRow: Codable {
    let id: String
    let cliId: String
    let title: String
    let cwd: String
    /// running: a turn is under way. asking: the last turn ended on a question for the person.
    /// unread: the last turn ended and the session has not been opened since. idle: nothing pending.
    let status: String
    let lastActivityAt: Double
}

/// Reads Claude's local session index: one JSON file per Code session under
/// ~/Library/Application Support/Claude/claude-code-sessions/<account>/<organization>/.
/// CCSwift keeps every account's folder the same, so the folder written last is the one the
/// open account uses. The files are the desktop app's own, not a published format: a field
/// that goes missing makes a row fall back, never the panel fail.
final class SessionIndex {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")

    /// A turn with no activity for this long is not counted as running (a crash leaves no end mark).
    private let staleRunMs: Double = 30 * 60 * 1000
    static let transcripts = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    private var cache: [String: (mtime: Date, row: SessionRow?)] = [:]
    private var claudeLaunchMs: Double = 0

    /// The organization folder written most recently, or nil when Claude has none.
    func currentFolder() -> URL? {
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil) else { return nil }
        var best: (URL, Date)?
        for account in accounts where account.hasDirectoryPath {
            guard let orgs = try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for org in orgs where org.hasDirectoryPath {
                let m = (try? org.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if best == nil || m > best!.1 { best = (org, m) }
            }
        }
        return best?.0
    }

    /// Every unarchived session, re-reading only files that changed since the last call.
    func read() -> (rows: [SessionRow], error: String?) {
        guard let dir = currentFolder() else { return ([], "NO_INDEX") }
        let launch = (NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first?.launchDate?.timeIntervalSince1970 ?? 0) * 1000
        if launch != claudeLaunchMs { claudeLaunchMs = launch; cache.removeAll() }
        let fm = FileManager.default
        let now = Date().timeIntervalSince1970 * 1000
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var seen = Set<String>()
        for file in files where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
            let key = file.path
            seen.insert(key)
            let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            // Status also depends on the clock (stale runs), so recent files are read again.
            if let hit = cache[key], hit.mtime == mtime, now - mtime.timeIntervalSince1970 * 1000 > staleRunMs { continue }
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue } // mid-write: next event reads it
            cache[key] = (mtime, row(obj, now: now))
        }
        for key in cache.keys where !seen.contains(key) { cache.removeValue(forKey: key) }
        return (cache.values.compactMap { $0.row }, nil)
    }

    private func row(_ f: [String: Any], now: Double) -> SessionRow? {
        guard let id = f["sessionId"] as? String, (f["isArchived"] as? Bool) != true else { return nil }
        func num(_ k: String) -> Double { (f[k] as? NSNumber)?.doubleValue ?? 0 }
        let userAt = num("latestUserFrameAt"), edgeAt = num("lastTurnEdgeAt"), lastAt = num("lastActivityAt")
        let cli = f["cliSessionId"] as? String ?? "", cwd = f["cwd"] as? String ?? ""
        let askAt = ((f["standingAsk"] as? [String: Any])?["at"] as? NSNumber)?.doubleValue ?? 0
        // The index is written at turn edges, so mid-turn it can still look finished: a recently
        // touched session is judged by the tail of its transcript instead.
        let recent = now - max(lastAt, edgeAt, userAt) < staleRunMs
        let status: String
        if (userAt > edgeAt && recent) || (recent && transcriptSaysRunning(cli: cli, cwd: cwd, now: now)) { status = "running" }
        else if askAt > 0 && askAt >= edgeAt && userAt <= askAt { status = "asking" }
        // Claude keeps "unread" in memory, so a turn that ended before Claude last started is read.
        else if num("completedTurns") > 0 && edgeAt > num("lastFocusedAt") + 3000 && edgeAt > claudeLaunchMs { status = "unread" }
        else { status = "idle" }
        return SessionRow(id: id, cliId: cli, title: f["title"] as? String ?? "",
                          cwd: cwd, status: status, lastActivityAt: max(lastAt, edgeAt))
    }

    /// Whether the transcript's last message is mid-turn: the model asked for a tool, or a prompt
    /// or tool result is waiting on the model. An interrupted turn and a stale file are not running.
    private func transcriptSaysRunning(cli: String, cwd: String, now: Double) -> Bool {
        guard !cli.isEmpty, let url = transcript(cli: cli, cwd: cwd),
              let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              now - mtime.timeIntervalSince1970 * 1000 < staleRunMs,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65536 ? size - 65536 : 0)
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in tail.split(separator: "\n").reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant" else { continue }
            let message = obj["message"] as? [String: Any] ?? [:]
            if type == "assistant" { return (message["stop_reason"] as? String) != "end_turn" }
            if line.contains("[Request interrupted") { return false }
            return true
        }
        return false
    }

    private var transcriptPaths: [String: URL] = [:]

    /// ~/.claude/projects/<cwd with every non-alphanumeric as "-">/<cli>.jsonl, else a search.
    private func transcript(cli: String, cwd: String) -> URL? {
        if let hit = transcriptPaths[cli], FileManager.default.fileExists(atPath: hit.path) { return hit }
        let encoded = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        var found: URL? = Self.transcripts.appendingPathComponent(encoded).appendingPathComponent("\(cli).jsonl")
        if !FileManager.default.fileExists(atPath: found!.path) {
            found = nil
            let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.transcripts, includingPropertiesForKeys: nil)) ?? []
            for dir in dirs {
                let candidate = dir.appendingPathComponent("\(cli).jsonl")
                if FileManager.default.fileExists(atPath: candidate.path) { found = candidate; break }
            }
        }
        if let found { transcriptPaths[cli] = found }
        return found
    }
}

/// How much of the plan is used, from Claude Desktop's own record. Desktop asks claude.ai while it
/// runs and keeps the answers in plan-usage-history.json (fh: the 5-hour window, sd: the weekly
/// one, in percent), each labelled with its organization. Read only: no sign-in, no network.
struct PlanUsage: Codable {
    let fiveHour: Double?
    let weekly: Double?
    /// When Desktop read it, in milliseconds.
    let at: Double

    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")

    /// The newest sample for the organization (the index folder's name), else the newest of all.
    static func latest(org: String?) -> PlanUsage? {
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let samples = obj["samples"] as? [[String: Any]] else { return nil }
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        var best: PlanUsage?, bestOrg: PlanUsage?
        for sample in samples {
            guard let t = num(sample["t"]) else { continue }
            let u = sample["u"] as? [String: Any] ?? sample
            let usage = PlanUsage(fiveHour: num(u["fh"]), weekly: num(u["sd"]), at: t)
            if usage.fiveHour == nil && usage.weekly == nil { continue }
            if best == nil || t > best!.at { best = usage }
            if let org, sample["org"] as? String == org, bestOrg == nil || t > bestOrg!.at { bestOrg = usage }
        }
        return bestOrg ?? best
    }
}

