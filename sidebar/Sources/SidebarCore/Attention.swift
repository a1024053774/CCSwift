import Foundation

/// What a session's record says, whichever account's copy it came from.
public struct SessionFacts: Equatable {
    public var id: String
    public var running = false
    /// When the last turn ended, and how many have.
    public var turnEndedAt = 0.0
    public var turns = 0
    /// When Claude last showed the session (set as it comes into view, not while it stays there).
    public var shownAt = 0.0
    /// When the person last sent something.
    public var sentAt = 0.0
    /// When the last turn ended on a question that still stands; 0 when none does.
    public var askedAt = 0.0

    public init(id: String) { self.id = id }
}

public enum Status: String, Codable {
    /// A turn is under way.
    case running
    /// The last turn ended on a question for the person.
    case asking
    /// The last turn ended while the person was not looking, and they have not looked since.
    case unread
    case idle
}

/// What the person has seen and dealt with. Claude keeps this in memory and in each account's web
/// storage, so it is lost when an account switch restarts Claude; this copy belongs to no account.
public struct Attention: Codable, Equatable {
    /// session -> the end of the newest turn the person has seen.
    var seen: [String: Double] = [:]
    /// session -> the question the person marked as dealt with.
    var handled: [String: Double] = [:]
    /// Whether a first look was taken: everything finished before it counts as seen.
    var started = false

    public init() {}

    /// Take in how every session stands now and say what each needs. `claudeInFront` decides
    /// whether the session shown last is being looked at.
    public mutating func observe(_ sessions: [SessionFacts], claudeInFront: Bool) -> [String: Status] {
        guard !sessions.isEmpty else { return [:] }
        if !started {
            for s in sessions { seen[s.id] = s.turnEndedAt }
            started = true
        }
        let inView = claudeInFront ? sessions.filter { $0.shownAt > 0 }.max { $0.shownAt < $1.shownAt }?.id : nil
        var out: [String: Status] = [:]
        for s in sessions {
            if s.running { out[s.id] = .running; continue }
            if s.shownAt >= s.turnEndedAt || s.id == inView { seen[s.id] = max(seen[s.id] ?? 0, s.turnEndedAt) }
            let asks = s.askedAt > 0 && s.askedAt >= s.turnEndedAt && s.sentAt <= s.askedAt && s.askedAt > handled[s.id] ?? 0
            out[s.id] = asks ? .asking : s.turns > 0 && s.turnEndedAt > seen[s.id] ?? 0 ? .unread : .idle
        }
        let ids = Set(out.keys)
        seen = seen.filter { ids.contains($0.key) }
        handled = handled.filter { ids.contains($0.key) }
        return out
    }

    /// The person is done with the session as it stands, without opening it.
    public mutating func markHandled(_ s: SessionFacts) {
        seen[s.id] = max(seen[s.id] ?? 0, s.turnEndedAt)
        handled[s.id] = max(handled[s.id] ?? 0, s.askedAt)
    }

    /// What is noted about some sessions: session -> (seen, handled).
    public typealias Marks = [String: (seen: Double?, handled: Double?)]

    public func marks(of ids: [String]) -> Marks {
        Dictionary(uniqueKeysWithValues: Set(ids).map { ($0, (seen[$0], handled[$0])) })
    }

    /// Put `marks` back, leaving other sessions as they are.
    public mutating func restore(_ marks: Marks) {
        for (id, mark) in marks { (seen[id], handled[id]) = (mark.seen, mark.handled) }
    }
}
