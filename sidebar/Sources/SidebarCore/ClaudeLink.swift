import Foundation

/// Links Claude's desktop app opens itself.
public enum ClaudeLink {
    /// A new Code session's draft, in `folder` when there is one: the link behind Claude's own
    /// "New Claude Code Session Here" in Finder.
    public static func newSession(in folder: String?) -> URL {
        // Claude reads the query as a web form does, where a bare "+" is a space.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        let query = folder.flatMap { $0.addingPercentEncoding(withAllowedCharacters: plain) }.map { "?folder=" + $0 } ?? ""
        return URL(string: "claude://code/new" + query)!
    }
}
