import CoreGraphics
import Foundation
import Testing
@testable import SidebarCore

private func session(_ id: String, ended: Double = 0, shown: Double = 0, sent: Double = 0, asked: Double = 0, running: Bool = false) -> SessionFacts {
    var s = SessionFacts(id: id)
    (s.turnEndedAt, s.shownAt, s.sentAt, s.askedAt, s.running, s.turns) = (ended, shown, sent, asked, running, ended > 0 ? 1 : 0)
    return s
}

@Suite struct AttentionTests {
    /// Claude restarts at every account switch; what was waiting before must still be waiting.
    @Test func unreadAndAskingSurviveARestart() throws {
        var a = Attention()
        _ = a.observe([session("bg", ended: 10, shown: 5), session("open", ended: 10, shown: 20)], claudeInFront: true)
        let after = [session("bg", ended: 100, shown: 5), session("ask", ended: 90, shown: 50, asked: 90), session("open", ended: 10, shown: 80)]
        #expect(a.observe(after, claudeInFront: true) == ["bg": .unread, "ask": .asking, "open": .idle])
        var restored = try JSONDecoder().decode(Attention.self, from: JSONEncoder().encode(a))
        #expect(restored.observe(after, claudeInFront: false) == ["bg": .unread, "ask": .asking, "open": .idle])
    }

    /// Claude notes when a session comes into view, not that it stays there: a turn that ends
    /// under the person's eyes ends after that time, and is not unread.
    @Test func aTurnWatchedToItsEndIsNotUnread() {
        var a = Attention()
        _ = a.observe([session("x", ended: 10, shown: 50), session("y", ended: 10, shown: 20)], claudeInFront: true)
        #expect(a.observe([session("x", ended: 100, shown: 50), session("y", ended: 10, shown: 20)], claudeInFront: true)["x"] == .idle)
        // Looking at another session later does not make it unread.
        #expect(a.observe([session("x", ended: 100, shown: 50), session("y", ended: 10, shown: 200)], claudeInFront: true)["x"] == .idle)
    }

    @Test func aTurnThatEndsBehindAnotherAppIsUnreadUntilOpened() {
        var a = Attention()
        _ = a.observe([session("x", ended: 10, shown: 50)], claudeInFront: true)
        #expect(a.observe([session("x", ended: 100, shown: 50)], claudeInFront: false)["x"] == .unread)
        #expect(a.observe([session("x", ended: 100, shown: 120)], claudeInFront: false)["x"] == .idle)
    }

    @Test func everythingFinishedBeforeTheFirstLookCountsAsSeenButQuestionsStand() {
        var a = Attention()
        #expect(a.observe([session("x", ended: 10), session("q", ended: 10, asked: 10)], claudeInFront: false) == ["x": .idle, "q": .asking])
    }

    @Test func handlingClearsThisQuestionNotTheNext() {
        var a = Attention()
        let q = session("q", ended: 10, asked: 10)
        _ = a.observe([q], claudeInFront: false)
        a.markHandled(q)
        #expect(a.observe([q], claudeInFront: false)["q"] == .idle)
        #expect(a.observe([session("q", ended: 30, sent: 20, asked: 30)], claudeInFront: false)["q"] == .asking)
        // Answered: the person has sent something since.
        #expect(a.observe([session("q", ended: 30, shown: 35, sent: 40, asked: 30)], claudeInFront: false)["q"] == .idle)
    }

    @Test func undoingPutsBackOnlyWhatWasHandled() {
        var a = Attention()
        _ = a.observe([session("q", ended: 10, asked: 10), session("u", ended: 5)], claudeInFront: false)
        let now = [session("q", ended: 10, asked: 10), session("u", ended: 20), session("v", ended: 30)]
        #expect(a.observe(now, claudeInFront: false) == ["q": .asking, "u": .unread, "v": .unread])
        a.markHandled(now[2])
        let before = a.marks(of: ["q", "u"])
        now[0...1].forEach { a.markHandled($0) }
        #expect(a.observe(now, claudeInFront: false) == ["q": .idle, "u": .idle, "v": .idle])
        a.restore(before)
        #expect(a.observe(now, claudeInFront: false) == ["q": .asking, "u": .unread, "v": .idle])
    }

    /// The index can be unreadable for a moment; that must not forget what was seen.
    @Test func anEmptyReadForgetsNothing() {
        var a = Attention()
        _ = a.observe([session("x", ended: 10)], claudeInFront: false)
        _ = a.observe([], claudeInFront: false)
        #expect(a.observe([session("x", ended: 10)], claudeInFront: false)["x"] == .idle)
    }
}

@Suite struct WindowFitTests {
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1000)

    @Test func aFullWidthWindowGivesUpExactlyTheRoomNeeded() {
        #expect(WindowFit.claude(screen, on: screen, room: 386) == CGRect(x: 0, y: 0, width: 1534, height: 1000))
    }

    @Test func aNarrowerWindowMovesOverAndKeepsItsSize() {
        let w = CGRect(x: 900, y: 50, width: 1000, height: 800)
        #expect(WindowFit.claude(w, on: screen, room: 386) == CGRect(x: 534, y: 50, width: 1000, height: 800))
    }

    @Test func aWindowWithRoomStaysPutAndATinyScreenIsLeftAlone() {
        let w = CGRect(x: 100, y: 50, width: 1000, height: 800)
        #expect(WindowFit.claude(w, on: screen, room: 386) == w)
        let small = CGRect(x: 0, y: 0, width: 900, height: 600)
        #expect(WindowFit.claude(small, on: small, room: 386) == nil)
    }

    /// Claude can end up a little wider than asked: the panel then covers that little, not its full
    /// width.
    @Test func thePanelCoversNoMoreThanItMust() {
        func x(_ claudeWidth: CGFloat) -> CGFloat {
            WindowFit.panel(beside: CGRect(x: 0, y: 0, width: claudeWidth, height: 1000), on: screen, width: 380, gap: 6).minX
        }
        #expect(x(1000) == 1006)
        #expect(x(1534) == 1540)
        #expect(x(1545) == 1540)
        #expect(x(1920) == 1540)
    }

    /// The point of making room: on the second screen too, the panel and Claude do not overlap.
    @Test func thePanelNeverCoversAWindowThatMadeRoom() throws {
        for origin in [CGFloat(0), -1440] {
            let s = CGRect(x: origin, y: 0, width: 1440, height: 900)
            let claude = try #require(WindowFit.claude(s, on: s, room: 386))
            let panel = WindowFit.panel(beside: claude, on: s, width: 380, gap: 6)
            #expect(!panel.intersects(claude) && s.contains(panel))
        }
    }
}

@Suite final class SessionIndexTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-\(UUID().uuidString)")
    let now = 2_000_000_000_000.0
    deinit { try? FileManager.default.removeItem(at: dir) }

    func record(_ folder: String, _ id: String, at ms: Double, _ fields: [String: Any]) throws {
        let url = dir.appendingPathComponent("Claude/claude-code-sessions/\(folder)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let body = fields.merging(["sessionId": "local_\(id)", "cwd": "/p"]) { a, _ in a }
        let file = url.appendingPathComponent("local_\(id).json")
        try JSONSerialization.data(withJSONObject: body).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: ms / 1000)], ofItemAtPath: file.path)
    }

    func titles(exclude: [String] = [], signedIn: String? = nil) -> [String]? {
        let index = SessionIndex(claudeData: dir.appendingPathComponent("Claude"), transcripts: dir.appendingPathComponent("projects"))
        var a = Attention()
        return index.read(exclude: exclude, signedIn: signedIn, attention: &a, claudeInFront: true, now: now)?.map(\.title).sorted()
    }

    /// Syncing writes the other accounts' folders last, so the newest folder is not the open one.
    @Test func eachSessionComesFromItsNewestCopy() throws {
        try record("A/o", "1", at: 2_000, ["title": "1 new"])
        try record("B/o", "1", at: 1_000, ["title": "1 old"])
        try record("A/o", "2", at: 1_000, ["title": "2 old"])
        try record("B/o", "2", at: 3_000, ["title": "2 new"])
        #expect(titles() == ["1 new", "2 new"])
    }

    @Test func deletedArchivedAndSeparateAccountsStayOut() throws {
        try record("A/o", "1", at: 1_000, ["title": "kept"])
        try record("B/o", "2", at: 1_000, ["title": "deleted in A"])
        try record("B/o", "3", at: 1_000, ["title": "archived", "isArchived": true])
        try record("C/o", "4", at: 1_000, ["title": "separate"])
        try "5000".write(to: dir.appendingPathComponent("Claude/claude-code-sessions/A/o/deleted_2"), atomically: true, encoding: .utf8)
        #expect(titles(exclude: ["C"], signedIn: "A") == ["kept"])
        #expect(titles(exclude: ["C"], signedIn: "C") == ["separate"])
    }

    @Test func noIndexIsToldApartFromNoSessions() { #expect(titles() == nil) }
}

/// Claude reads the link with URLSearchParams, so the folder must come out of a form decode unchanged.
@Test func aNewSessionLinkKeepsTheFolderAsItIs() {
    func folder(_ link: URL) -> String? {
        link.query()?.replacingOccurrences(of: "folder=", with: "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
    for path in ["/Users/ada/My Code/C++ & co/a?b#c=d%20", "/Users/ada/国产 Jev"] {
        let link = ClaudeLink.newSession(in: path)
        #expect(link.absoluteString.hasPrefix("claude://code/new?folder="))
        #expect(link.query()?.contains("&") == false)
        #expect(folder(link) == path)
    }
    #expect(ClaudeLink.newSession(in: nil).absoluteString == "claude://code/new")
}
