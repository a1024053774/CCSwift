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

    static let collapsedWidth: CGFloat = 40
    static let gap: CGFloat = 6

    func applicationDidFinishLaunching(_ note: Notification) {
        buildPanel()
        buildStatusItem()
        tracker.onChange = { [weak self] in self?.place(); if self?.tracker.isClaudeFrontmost == true { self?.push() } }
        tracker.onAccessChange = { [weak self] in self?.push() }
        watcher = FolderWatcher(paths: [SessionIndex.root.path, TreeStore.dir.path, SessionIndex.transcripts.path]) { [weak self] in self?.push() }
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

        // The system's own sidebar material behind a transparent page: the panel looks like part
        // of macOS and follows light, dark and the desktop behind it.
        let glass = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: settings.width, height: 600))
        glass.material = .sidebar
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 12
        glass.layer?.masksToBounds = true
        glass.maskImage = Self.roundedMask(radius: 12)
        panel.contentView = glass

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "st")
        web = PanelWebView(frame: glass.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        glass.addSubview(web)

        if let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web") {
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
    }

    /// A stretchable rounded-rectangle mask, so the material's corners are rounded too.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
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
        let usage = PlanUsage.latest(org: index.currentFolder()?.lastPathComponent)
        let usageJSON = usage.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "null"
        let js = """
        window.ST && ST.update({rows: \(rowsJSON), error: \(errorJSON), config: \(store.readConfig()), usage: \(usageJSON), \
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
        case "copy":
            if let text = body["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "reveal":
            if let path = body["path"] as? String { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case "menu":
            showMenu(body)
        case "pickColor":
            pickColor(request: body["request"] as? String ?? "", hex: body["hex"] as? String ?? "#3b82f6")
        default:
            break
        }
    }

    // MARK: native menus and colour picking

    /// Shows a menu the page described: items {id, title, color?, checked?, destructive?,
    /// separator?, items?}. The choice goes back as ST.menuDone(request, id).
    private func showMenu(_ body: [String: Any]) {
        guard let items = body["items"] as? [[String: Any]] else { return }
        let request = body["request"] as? String ?? ""
        let menu = buildMenu(items, request: request)
        let x = (body["x"] as? Double) ?? 0, y = (body["y"] as? Double) ?? 0
        let point = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
        menuPickedSomething = false
        menu.popUp(positioning: nil, at: point, in: web)
        // popUp returns once the menu closes; a menu closed without a pick still answers.
        if !menuPickedSomething { web.evaluateJavaScript("window.ST && ST.menuDone(\(Self.jsString(request)), null)") }
    }

    private func buildMenu(_ items: [[String: Any]], request: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for spec in items {
            if spec["separator"] as? Bool == true { menu.addItem(.separator()); continue }
            if let label = spec["label"] as? String {
                let header = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header); continue
            }
            let item = NSMenuItem(title: spec["title"] as? String ?? "", action: #selector(menuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [request, spec["id"] as? String ?? ""]
            item.state = (spec["checked"] as? Bool == true) ? .on : .off
            if let hex = spec["color"] as? String { item.image = Self.swatch(hex) }
            if spec["destructive"] as? Bool == true {
                item.attributedTitle = NSAttributedString(string: item.title, attributes: [.foregroundColor: NSColor.systemRed])
            }
            if let sub = spec["items"] as? [[String: Any]] {
                item.action = nil
                item.submenu = buildMenu(sub, request: request)
            }
            menu.addItem(item)
        }
        return menu
    }

    private var menuPickedSomething = false

    @objc private func menuPicked(_ item: NSMenuItem) {
        menuPickedSomething = true
        guard let pair = item.representedObject as? [String], pair.count == 2 else { return }
        web.evaluateJavaScript("window.ST && ST.menuDone(\(Self.jsString(pair[0])), \(Self.jsString(pair[1])))")
    }

    static func swatch(_ hex: String) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            (NSColor(hex: hex) ?? .gray).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }

    static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    private var colorRequest = ""

    /// The system colour picker; each pick goes back as ST.colorDone(request, "#rrggbb").
    private func pickColor(request: String, hex: String) {
        colorRequest = request
        let picker = NSColorPanel.shared
        picker.showsAlpha = false
        picker.color = NSColor(hex: hex) ?? .systemBlue
        picker.setTarget(self)
        picker.setAction(#selector(colorChanged(_:)))
        picker.isContinuous = false
        NSApp.activate(ignoringOtherApps: true)
        picker.orderFront(nil)
    }

    @objc private func colorChanged(_ picker: NSColorPanel) {
        guard let c = picker.color.usingColorSpace(.sRGB) else { return }
        let hex = String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
        web.evaluateJavaScript("window.ST && ST.colorDone(\(Self.jsString(colorRequest)), \(Self.jsString(hex)))")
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

extension NSColor {
    convenience init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

// `SessionTree --dump-status` prints each session's status as the panel sees it, for checking
// the status rules against Claude's own view.
if CommandLine.arguments.contains("--dump-json") {
    let rows = SessionIndex().read().rows
    print(String(decoding: (try? JSONEncoder().encode(rows)) ?? Data(), as: UTF8.self))
    exit(0)
}
if CommandLine.arguments.contains("--dump-status") {
    for row in SessionIndex().read().rows.sorted(by: { $0.lastActivityAt > $1.lastActivityAt }).prefix(40) {
        print(row.id, row.status, row.title)
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
