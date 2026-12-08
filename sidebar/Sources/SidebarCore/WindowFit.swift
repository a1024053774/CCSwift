import CoreGraphics

/// Making room at the right of Claude's window, in screen coordinates.
public enum WindowFit {
    /// Claude is not made narrower than this; the panel covers its edge instead.
    public static let narrowest: CGFloat = 640

    /// Where Claude's window goes so that `room` points at its right stay free on `screen`: where it
    /// is when they already are, else moved over, else made narrower. Nil when that cannot be done.
    public static func claude(_ window: CGRect, on screen: CGRect, room: CGFloat) -> CGRect? {
        let edge = screen.maxX - room
        if window.maxX <= edge { return window }
        let width = min(window.width, edge - screen.minX)
        guard width >= min(narrowest, window.width) else { return nil }
        return CGRect(x: edge - width, y: window.minY, width: width, height: window.height)
    }

    /// The panel at the right of `claude`: outside it when the screen has room, else over its edge.
    public static func panel(beside claude: CGRect, on screen: CGRect, width: CGFloat, gap: CGFloat) -> CGRect {
        let outside = claude.maxX + gap
        let x = outside + width > screen.maxX + 1 ? min(claude.maxX, screen.maxX) - width : outside
        return CGRect(x: x, y: claude.minY, width: width, height: claude.height)
    }
}
