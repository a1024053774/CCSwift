import AppKit
import WebKit

/// A panel that can take typing (search, renames) without pulling focus away from Claude
/// until the person clicks into a field.
final class SidePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Clicks land on the first try, even while Claude is the active app.
final class PanelWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var panel: SidePanel!
    private var web: PanelWebView!
    private var statusItem: NSStatusItem!
    private let tracker = ClaudeWindowTracker()
    private let index = SessionIndex()
    private let store = TreeStore()
    private var settings = PanelSettings.load()
    private var watcher: FolderWatcher?
    private var hiddenByUser = false
    private var pageReady = false

    static let collapsedWidth: CGFloat = 30
    static let gap: CGFloat = 6

    func applicationDidFinishLaunching(_ note: Notification) {
        buildPanel()
        buildStatusItem()
        tracker.onChange = { [weak self] in self?.place() }
        watcher = FolderWatcher(paths: [SessionIndex.root.path, TreeStore.dir.path]) { [weak self] in self?.push() }
        place()
    }

    // MARK: window

    private func buildPanel() {
        panel = SidePanel(contentRect: NSRect(x: 0, y: 0, width: settings.width, height: 600),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "st")
        web = PanelWebView(frame: panel.contentView!.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        panel.contentView = web

        if let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web") {
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
    }

    /// Sits the panel against Claude's window, on the chosen side; outside the window when the
    /// screen has room, else just inside its edge. Hidden while another app is in front.
    private func place() {
        guard !hiddenByUser, let claude = tracker.claudeFrame(),
              tracker.isClaudeFrontmost || NSApp.isActive || panel.isKeyWindow else {
            panel.orderOut(nil)
            return
        }
        let width = settings.collapsed ? Self.collapsedWidth : CGFloat(settings.width)
        let screen = NSScreen.screens.first { $0.frame.intersects(claude) }?.visibleFrame ?? claude
        var x: CGFloat
        if settings.side == "left" {
            x = claude.minX - width - Self.gap
            if x < screen.minX { x = claude.minX }
        } else {
            x = claude.maxX + Self.gap
            if x + width > screen.maxX { x = claude.maxX - width }
        }
        let frame = NSRect(x: x, y: claude.minY, width: width, height: claude.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.orderFrontRegardless()
    }

    // MARK: data to the page

    private func push() {
        guard pageReady else { return }
        let (rows, error) = index.read()
        let rowsJSON = (try? JSONEncoder().encode(rows)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let settingsJSON = (try? JSONEncoder().encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let lang = (Locale.preferredLanguages.first ?? "en").hasPrefix("zh") ? "zh" : "en"
        let errorJSON = error.map { "\"\($0)\"" } ?? "null"
        let js = """
        window.ST && ST.update({rows: \(rowsJSON), error: \(errorJSON), config: \(store.readConfig()), \
        settings: \(settingsJSON), canFollow: \(tracker.canFollowLive), systemLang: "\(lang)", now: \(Date().timeIntervalSince1970 * 1000)})
        """
        web.evaluateJavaScript(js)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        push()
    }

    // MARK: messages from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "open":
            if let id = body["id"] as? String, let url = URL(string: "claude://claude.ai/epitaxy/\(id)") {
                NSWorkspace.shared.open(url)
            }
        case "saveConfig":
            if let config = body["config"] { store.writeConfig(config) }
        case "setSide":
            settings.side = (body["side"] as? String) == "left" ? "left" : "right"
            settings.save(); place(); push()
        case "setCollapsed":
            settings.collapsed = body["value"] as? Bool ?? false
            settings.save(); place(); push()
        case "setWidth":
            if let w = body["width"] as? Double { settings.width = min(max(w, 260), 520); settings.save(); place() }
        case "refresh":
            push()
        case "askAccessibility":
            tracker.askForAccessibility()
        default:
            break
        }
    }

    // MARK: menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Session Tree")
        let menu = NSMenu()
        menu.addItem(withTitle: zh ? "显示 / 隐藏面板" : "Show / Hide Panel", action: #selector(toggleShown), keyEquivalent: "")
        menu.addItem(withTitle: zh ? "贴在左侧" : "Dock Left", action: #selector(dockLeft), keyEquivalent: "")
        menu.addItem(withTitle: zh ? "贴在右侧" : "Dock Right", action: #selector(dockRight), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: zh ? "允许跟随窗口移动（辅助功能）…" : "Follow Window Moves (Accessibility)…", action: #selector(askAX), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: zh ? "退出 Session Tree" : "Quit Session Tree", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items { item.target = item.action == #selector(NSApplication.terminate(_:)) ? NSApp : self }
        statusItem.menu = menu
    }

    private var zh: Bool { (Locale.preferredLanguages.first ?? "").hasPrefix("zh") }
    @objc private func toggleShown() { hiddenByUser.toggle(); if !hiddenByUser { NSRunningApplication(processIdentifier: tracker.claudeApp?.processIdentifier ?? 0)?.activate() }; place() }
    @objc private func dockLeft() { settings.side = "left"; settings.save(); place(); push() }
    @objc private func dockRight() { settings.side = "right"; settings.save(); place(); push() }
    @objc private func askAX() { tracker.askForAccessibility() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
