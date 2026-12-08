import Foundation

/// One Code session as the panel shows it.
struct SessionRow: Codable {
    let id: String
    let cliId: String
    let title: String
    let cwd: String
    /// running: a turn is under way. yours: the last turn ended and the session has not been
    /// opened since. idle: seen, nothing pending.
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
    private var cache: [String: (mtime: Date, row: SessionRow?)] = [:]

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
        let status: String
        if userAt > edgeAt && now - lastAt < staleRunMs { status = "running" }
        else if num("completedTurns") > 0 && edgeAt > num("lastFocusedAt") { status = "yours" }
        else { status = "idle" }
        return SessionRow(id: id, cliId: f["cliSessionId"] as? String ?? "", title: f["title"] as? String ?? "",
                          cwd: f["cwd"] as? String ?? "", status: status, lastActivityAt: lastAt)
    }
}
