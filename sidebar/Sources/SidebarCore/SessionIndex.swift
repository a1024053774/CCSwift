import Foundation

/// One Code session as the panel shows it.
public struct SessionRow: Codable {
    public let id: String
    public let title: String
    public let cwd: String
    public let status: Status
    public let lastActivityAt: Double
}

/// Reads Claude's local session index: one JSON file per Code session in a folder for every account
/// and organization, `claude-code-sessions/<account>/<organization>/`. CCSwift keeps those folders
/// the same, but the open account's is ahead of the others and a just-synced one looks newest, so no
/// single folder is the right one: each session is read from its newest copy. Accounts the person
/// keeps separate in CCSwift stay out. The files are Claude's own, not a published format: a field
/// that goes missing makes a row fall back, never the panel fail.
public final class SessionIndex {
    let root: URL
    let transcripts: URL
    /// A turn with no activity for this long is not counted as running (a crash leaves no end mark).
    static let staleRunMs: Double = 30 * 60 * 1000

    private struct Parsed {
        var mtime: Date
        var facts: SessionFacts
        var title: String, cwd: String, cli: String
        var lastActivityAt: Double
        var archived: Bool
    }
    private var cache: [URL: Parsed] = [:]
    private var transcriptPaths: [String: URL] = [:]
    /// What the last read found, by session.
    public private(set) var facts: [String: SessionFacts] = [:]

    public init(claudeData: URL, transcripts: URL) {
        root = claudeData.appendingPathComponent("claude-code-sessions")
        self.transcripts = transcripts
    }

    /// Every unarchived session, newest copy of each. `exclude` holds `<account>` and
    /// `<account>/<organization>` entries, as in CCSwift's settings; when `signedIn` is one of them,
    /// only its own sessions show. Nil when Claude has no index.
    public func read(exclude: [String], signedIn: String?, attention: inout Attention, claudeInFront: Bool,
                     now: Double = Date().timeIntervalSince1970 * 1000) -> [SessionRow]? {
        let folders = self.folders(exclude: exclude, signedIn: signedIn)
        guard !folders.isEmpty else { return nil }
        let fm = FileManager.default
        var newest: [String: (url: URL, mtime: Date)] = [:]
        var deleted: [String: Double] = [:]
        for folder in folders {
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let name = file.lastPathComponent
                if name.hasPrefix("local_"), name.hasSuffix(".json") {
                    let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let id = String(name.dropFirst(6).dropLast(5))
                    if newest[id].map({ mtime > $0.mtime }) ?? true { newest[id] = (file, mtime) }
                } else if name.hasPrefix("deleted_") {
                    // Claude's marker for a deleted session holds when that was.
                    let id = name.dropFirst(8), at = (try? String(contentsOf: file, encoding: .utf8)).flatMap { Double($0) } ?? 0
                    let key = String(id.hasPrefix("local_") ? id.dropFirst(6) : id)
                    deleted[key] = max(deleted[key] ?? 0, at)
                }
            }
        }
        var found: [Parsed] = []
        var kept: [URL: Parsed] = [:]
        for (id, copy) in newest {
            if let at = deleted[id], at >= copy.mtime.timeIntervalSince1970 * 1000 { continue }
            // A file caught mid-write keeps what it said before; the next event reads it.
            guard var p = cache[copy.url].flatMap({ $0.mtime == copy.mtime ? $0 : nil }) ?? parse(copy.url, copy.mtime) ?? cache[copy.url] else { continue }
            kept[copy.url] = p
            if p.archived { continue }
            p.facts.running = isRunning(p, now: now)
            found.append(p)
        }
        cache = kept
        facts = Dictionary(uniqueKeysWithValues: found.map { ($0.facts.id, $0.facts) })
        let status = attention.observe(found.map(\.facts), claudeInFront: claudeInFront)
        return found.map { SessionRow(id: $0.facts.id, title: $0.title, cwd: $0.cwd, status: status[$0.facts.id] ?? .idle, lastActivityAt: $0.lastActivityAt) }
    }

    private func folders(exclude: [String], signedIn: String?) -> [URL] {
        let fm = FileManager.default
        func dirs(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter(\.hasDirectoryPath)
        }
        let all = dirs(root).flatMap { account in dirs(account).map { (account.lastPathComponent, $0) } }
        if let signedIn, exclude.contains(where: { $0 == signedIn || $0.hasPrefix(signedIn + "/") }) {
            return all.filter { $0.0 == signedIn }.map(\.1)
        }
        return all.filter { !exclude.contains($0.0) && !exclude.contains("\($0.0)/\($0.1.lastPathComponent)") }.map(\.1)
    }

    private func parse(_ url: URL, _ mtime: Date) -> Parsed? {
        guard let data = try? Data(contentsOf: url),
              let f = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = f["sessionId"] as? String else { return nil }
        func num(_ k: String) -> Double { (f[k] as? NSNumber)?.doubleValue ?? 0 }
        var facts = SessionFacts(id: id)
        facts.turnEndedAt = num("lastTurnEdgeAt")
        facts.turns = Int(num("completedTurns"))
        facts.shownAt = num("lastFocusedAt")
        facts.sentAt = num("latestUserFrameAt")
        facts.askedAt = ((f["standingAsk"] as? [String: Any])?["at"] as? NSNumber)?.doubleValue ?? 0
        return Parsed(mtime: mtime, facts: facts, title: f["title"] as? String ?? "", cwd: f["cwd"] as? String ?? "",
                      cli: f["cliSessionId"] as? String ?? "", lastActivityAt: max(num("lastActivityAt"), num("lastTurnEdgeAt")),
                      archived: f["isArchived"] as? Bool == true)
    }

    /// The index is written at turn edges, so mid-turn it can still look finished: a session touched
    /// recently is judged by the tail of its transcript as well.
    private func isRunning(_ p: Parsed, now: Double) -> Bool {
        guard now - max(p.lastActivityAt, p.facts.sentAt) < Self.staleRunMs else { return false }
        return p.facts.sentAt > p.facts.turnEndedAt || transcriptIsMidTurn(cli: p.cli, cwd: p.cwd, now: now)
    }

    /// Whether the transcript's last message is mid-turn: the model asked for a tool, or a prompt
    /// or tool result is waiting on the model. An interrupted turn and a stale file are not running.
    private func transcriptIsMidTurn(cli: String, cwd: String, now: Double) -> Bool {
        guard !cli.isEmpty, let url = transcript(cli: cli, cwd: cwd),
              let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              now - mtime.timeIntervalSince1970 * 1000 < Self.staleRunMs,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65536 ? size - 65536 : 0)
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in tail.split(separator: "\n").reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant" else { continue }
            if type == "user" { return !line.contains("[Request interrupted") }
            return ((obj["message"] as? [String: Any])?["stop_reason"] as? String) != "end_turn"
        }
        return false
    }

    /// `<projects>/<cwd with every other character than a-z, A-Z, 0-9 as "-">/<cli>.jsonl`, else a search.
    private func transcript(cli: String, cwd: String) -> URL? {
        let fm = FileManager.default
        if let hit = transcriptPaths[cli], fm.fileExists(atPath: hit.path) { return hit }
        let encoded = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let usual = transcripts.appendingPathComponent(encoded)
        let others = { (try? fm.contentsOfDirectory(at: self.transcripts, includingPropertiesForKeys: nil)) ?? [] }
        let found = [usual].lazy.map { $0.appendingPathComponent("\(cli).jsonl") }.first { fm.fileExists(atPath: $0.path) }
            ?? others().lazy.map { $0.appendingPathComponent("\(cli).jsonl") }.first { fm.fileExists(atPath: $0.path) }
        transcriptPaths[cli] = found
        return found
    }
}
