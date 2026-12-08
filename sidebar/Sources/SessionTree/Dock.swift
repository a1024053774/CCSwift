import AppKit
import ApplicationServices

/// Finds Claude's main window and tells the panel where to sit. Reads only window positions:
/// Claude's own files and process are never touched.
///
/// Updates come from events, never a timer: Claude or this app coming to the front, screens
/// changing, and, once the person grants Accessibility, Claude's window moving or resizing.
final class ClaudeWindowTracker {
    static let bundleID = "com.anthropic.claudefordesktop"

    var onChange: () -> Void = {}
    var onAccessChange: () -> Void = {}
    private var observer: AXObserver?
    private var observedPid: pid_t = 0

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.attachIfNeeded()
                self?.onChange()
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
            self?.onChange()
        }
        attachIfNeeded()
    }

    var claudeApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
    }

    var isClaudeFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
    }

    /// Whether Accessibility is granted, which lets the panel follow Claude's window live.
    var canFollowLive: Bool { AXIsProcessTrusted() }

    func askForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Claude's largest on-screen window, in Cocoa screen coordinates (origin bottom-left).
    func claudeFrame() -> NSRect? {
        guard let pid = claudeApp?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var best: CGRect?
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width >= 400, rect.height >= 300 else { continue }
            if best == nil || rect.width * rect.height > best!.width * best!.height { best = rect }
        }
        guard let r = best, let primary = NSScreen.screens.first else { return nil }
        // CoreGraphics measures from the top of the primary screen; Cocoa from its bottom.
        return NSRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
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
            DispatchQueue.main.async { me.onChange() }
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
}
