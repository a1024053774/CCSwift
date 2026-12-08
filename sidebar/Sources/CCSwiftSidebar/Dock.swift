import AppKit
import ApplicationServices
import SidebarCore

/// Finds Claude's main window, tells the panel where to sit, and moves or narrows the window when
/// the panel would cover it. Claude's own files and process are never touched.
///
/// Updates come from events, never a timer: Claude or this app coming to the front, screens
/// changing, and, once the person grants Accessibility, Claude's window moving or resizing.
final class ClaudeWindowTracker {
    static let bundleID = "com.anthropic.claudefordesktop"

    /// An app came to the front, started or quit, or the space changed.
    var onChange: () -> Void = {}
    /// Claude's window or the screens moved or changed size; many of these come per second in a drag.
    var onMove: () -> Void = {}
    var onAccessChange: () -> Void = {}
    /// Claude started or came to the front.
    var onActivate: () -> Void = {}
    private var observer: AXObserver?
    private var observedPid: pid_t = 0

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if name == NSWorkspace.didActivateApplicationNotification { self?.front = app }
                self?.attachIfNeeded()
                self?.onChange()
                if app?.bundleIdentifier == Self.bundleID { self?.onActivate() }
            }
        }
        // macOS announces Accessibility changes for every app; re-check ours when it does, so a
        // grant made in System Settings takes effect without a restart.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.attachIfNeeded()
                self?.onAccessChange()
                self?.onChange()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.onMove()
        }
        attachIfNeeded()
    }

    var claudeApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
    }

    /// The app in front, as last announced: the workspace's own answer can lag behind the
    /// announcement.
    private var front = NSWorkspace.shared.frontmostApplication

    var isClaudeFrontmost: Bool { front?.bundleIdentifier == Self.bundleID }

    /// Whether Accessibility is granted, which lets the panel follow Claude's window live.
    var canFollowLive: Bool { AXIsProcessTrusted() }

    func askForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Where Claude's largest on-screen window is, in Cocoa screen coordinates (origin bottom-left).
    func claudeFrame() -> NSRect? { claudeWindow()?.frame }

    /// The same, with the window's number.
    func claudeWindow() -> (frame: NSRect, number: Int)? {
        guard let pid = claudeApp?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var best: (rect: CGRect, number: Int)?
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  let number = info[kCGWindowNumber as String] as? Int,
                  rect.width >= 400, rect.height >= 300 else { continue }
            if best == nil || rect.width * rect.height > best!.rect.width * best!.rect.height { best = (rect, number) }
        }
        return best.map { (Self.flipped($0.rect), $0.number) }
    }

    /// Listens to Claude's window moving and resizing, when Accessibility allows it.
    func attachIfNeeded() {
        guard AXIsProcessTrusted(), let pid = claudeApp?.processIdentifier, pid != observedPid else { return }
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
        }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<ClaudeWindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async { me.onMove() }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let app = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for note in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXFocusedWindowChangedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification, kAXWindowCreatedNotification] {
            AXObserverAddNotification(created, app, note as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedPid = pid
    }

    // MARK: making room

    /// The window as the person left it, and as this panel last set it.
    private var made: (window: AXUIElement, from: CGRect, to: CGRect)?
    /// A frame Claude did not take, and the one it kept; it is not asked again.
    private var refused: (asked: CGRect, kept: CGRect)?
    /// A change was made less than a moment ago.
    private var settling = false
    private var pending: DispatchWorkItem?

    /// Keep `room` points free beside Claude's window, once the person is not dragging it; 0 gives
    /// back what was taken. A window the person has changed since counts as it is now.
    func makeRoom(_ room: CGFloat) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if NSEvent.pressedMouseButtons != 0 { self?.makeRoom(room) } else { self?.makeRoomNow(room) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Give back what was taken, at once: the panel is quitting.
    func giveBack() {
        pending?.cancel()
        // While Claude is still animating the change, its window is at neither frame.
        if settling, let made { set(made.window, made.from) } else { makeRoomNow(0) }
    }

    private func makeRoomNow(_ room: CGFloat) {
        guard canFollowLive, let current = claudeFrame(), let screen = Self.screen(of: current),
              let window = axWindow(at: current), !isFullScreen(window) else { return }
        // Until a change has settled, the frame read can be one on the way there, not the person's.
        if settling { return }
        let from = made.flatMap { Self.near($0.to, current) ? $0.from : nil } ?? current
        let to = room == 0 ? from : WindowFit.claude(from, on: screen, room: room) ?? from
        made = Self.near(from, to) ? nil : (window, from, to)
        if Self.near(to, current) || refused.map({ Self.near($0.asked, to) && Self.near($0.kept, current) }) == true { return }
        set(window, to)
        settling = true
        // The window's last move can be announced before its new place can be read.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            settling = false
            guard let now = claudeFrame() else { return }
            refused = Self.near(now, to) ? nil : (to, now)
            onMove()
        }
    }

    /// The part of the screen Claude's window is mostly on that windows may use.
    static func screen(of window: CGRect) -> CGRect? {
        func shared(_ s: NSScreen) -> CGFloat { let i = s.frame.intersection(window); return i.isNull ? 0 : i.width * i.height }
        return NSScreen.screens.max { shared($0) < shared($1) }?.visibleFrame
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
    }

    private func axWindow(at frame: CGRect) -> AXUIElement? {
        guard let pid = claudeApp?.processIdentifier else { return nil }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
        return (value as? [AXUIElement])?.first { w in
            var p: CFTypeRef?, s: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p)
            AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s)
            guard let p, let s else { return false }
            var origin = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &origin)
            AXValueGetValue(s as! AXValue, .cgSize, &size)
            return Self.near(Self.flipped(CGRect(origin: origin, size: size)), frame)
        }
    }

    private func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value)
        return value as? Bool ?? false
    }

    private func set(_ window: AXUIElement, _ frame: CGRect) {
        let target = Self.flipped(frame)
        var origin = target.origin, size = target.size
        // Size, place, size: a window cannot be placed or grown past the edge it still touches.
        let p = AXValueCreate(.cgPoint, &origin)!, s = AXValueCreate(.cgSize, &size)!
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
    }

    /// Between Cocoa's screen coordinates (from the primary screen's bottom) and those of windows
    /// and Accessibility (from its top); the same either way.
    private static func flipped(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width, height: r.height)
    }
}
