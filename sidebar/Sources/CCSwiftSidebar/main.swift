import AppKit
import SidebarCore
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
    private let tracker = ClaudeWindowTracker()
    private let index = SessionIndex(claudeData: Places.claudeData, transcripts: Places.transcripts)
    private let store = TreeStore()
    private var settings = PanelSettings.load()
    /// What was chosen in CCSwift.
    private var chosen = CCSwift.settings()
    private var watcher: FolderWatcher?
    private var pageReady = false
    private var attention = (try? Data(contentsOf: Places.attention)).flatMap { try? JSONDecoder().decode(Attention.self, from: $0) } ?? Attention()
    /// What the last "handled" replaced, for undoing it.
    private var beforeHandled: Attention.Marks?
    private var accounts: CCSwift.Accounts?
    /// When the usage the accounts were last read with was written.
    private var usageRead = AppDelegate.modified(Places.liveUsage)
    /// The account a switch is heading for.
    private var switchingTo: String?

    static let collapsedWidth: CGFloat = 40
    static let gap: CGFloat = 6

    func applicationDidFinishLaunching(_ note: Notification) {
        guard chosen.sidePanel else { return NSApp.terminate(nil) }
        buildPanel()
        tracker.onChange = { [weak self] in
            guard let self else { return }
            place()
            if tracker.isClaudeFrontmost { push() }
        }
        tracker.onMove = { [weak self] in self?.place() }
        tracker.onActivate = { [weak self] in self?.readAccounts() }
        tracker.onAccessChange = { [weak self] in self?.push() }
        watcher = FolderWatcher(paths: [
            Places.claudeData.appendingPathComponent("claude-code-sessions").path, Places.state.path,
            TreeStore.dir.path, Places.transcripts.path,
        ]) { [weak self] in
            guard let self else { return }
            followChoices()
            let usage = Self.modified(Places.liveUsage)
            if usage != usageRead { usageRead = usage; readAccounts() } else { push() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == CCSwift.bundleID { NSApp.terminate(nil) }
        }
        place()
        readAccounts()
    }

    func applicationWillTerminate(_ note: Notification) {
        tracker.giveBack()
    }

    private var zh: Bool { (Locale.preferredLanguages.first ?? "").hasPrefix("zh") }

    /// Take up what changed in CCSwift: the panel turned off, folded, or behaving differently.
    private func followChoices() {
        let now = CCSwift.settings(), own = PanelSettings.load()
        guard now.sidePanel else { return NSApp.terminate(nil) }
        guard now != chosen || own != settings else { return }
        (chosen, settings) = (now, own)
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

    /// Sits the panel at the right of Claude's window, and has the window make room.
    /// Where it cannot (full screen, no Accessibility, a small screen) the panel covers its edge.
    /// While another app is in front it is hidden, or stays beside Claude's window, behind whatever
    /// covers that.
    private func place() {
        let inFront = tracker.isClaudeFrontmost || NSApp.isActive || panel.isKeyWindow
        guard let (claude, window) = tracker.claudeWindow(), let screen = ClaudeWindowTracker.screen(of: claude),
              inFront || !chosen.sidePanelHides else {
            panel.orderOut(nil)
            return
        }
        let width = settings.collapsed ? Self.collapsedWidth : CGFloat(settings.width.rounded())
        let frame = WindowFit.panel(beside: claude, on: screen, width: width, gap: Self.gap)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.level = inFront ? .floating : .normal
        if inFront { panel.orderFrontRegardless() } else { panel.order(.above, relativeTo: window) }
        tracker.makeRoom(chosen.sidePanelMakesRoom ? width + Self.gap : 0)
    }

    // MARK: data to the page

    private func push() {
        guard pageReady else { return }
        let before = attention
        let rows = index.read(exclude: chosen.exclude, signedIn: accounts?.signedIn, attention: &attention,
                              claudeInFront: tracker.isClaudeFrontmost)
        if attention != before { saveAttention() }
        let lang = zh ? "zh" : "en"
        web.evaluateJavaScript("""
        window.ST && ST.update({rows: \(Self.json(rows ?? [])), error: \(rows == nil ? "\"NO_INDEX\"" : "null"), \
        config: \(store.readConfig()), accounts: \(Self.json(accounts?.accounts ?? [])), switchingTo: \(Self.json([switchingTo]))[0], \
        settings: \(Self.json(settings)), canFollow: \(tracker.canFollowLive), systemLang: "\(lang)", now: \(Date().timeIntervalSince1970 * 1000)})
        """)
    }

    private static func json(_ value: some Encodable) -> String {
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private func saveAttention() {
        guard let data = try? JSONEncoder().encode(attention) else { return }
        try? FileManager.default.createDirectory(at: Places.state, withIntermediateDirectories: true)
        try? data.write(to: Places.attention, options: .atomic)
    }

    // MARK: accounts

    private static func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    private func readAccounts() {
        CCSwift.accounts { [weak self] found in
            guard let self, let found else { return }
            accounts = found
            push()
        }
    }

    /// Switching restarts Claude, so the person confirms it first.
    private func switchAccount(_ id: String) {
        guard switchingTo == nil, let account = accounts?.accounts.first(where: { $0.account == id }) else { return }
        let running = index.facts.values.filter(\.running).count
        let alert = NSAlert()
        alert.messageText = zh ? "切换到 \(account.name)？" : "Switch to \(account.name)?"
        alert.informativeText = zh
            ? "Claude 会退出并用这个账号重新打开，会话会先同步过去。" + (running > 0 ? "现在有 \(running) 个会话正在跑，Claude 会先问你怎么处理。" : "")
            : "Claude quits and opens again on this account, with your sessions synced first." + (running > 0 ? " \(running) sessions are running; Claude will ask about them." : "")
        alert.addButton(withTitle: zh ? "切换" : "Switch")
        alert.addButton(withTitle: zh ? "取消" : "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        switchingTo = id
        push()
        tracker.claudeApp?.activate()
        CCSwift.switchTo(id) { [weak self] failure in
            guard let self else { return }
            switchingTo = nil
            readAccounts()
            push()
            if let failure {
                let alert = NSAlert()
                alert.messageText = zh ? "没有切换成功" : "The switch did not go through"
                alert.informativeText = failure
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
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
        case "newSession":
            newSession(in: body["path"] as? String)
        case "chooseFolder":
            chooseFolder(request: body["request"] as? String ?? "")
        case "saveConfig":
            if let config = body["config"] { store.writeConfig(config) }
        case "setCollapsed":
            settings.collapsed = body["value"] as? Bool ?? false
            settings.save(); place(); push()
        case "setWidth":
            if let w = body["width"] as? Double { settings.width = min(max(w.rounded(), 260), 520); settings.save(); place() }
        case "refresh":
            readAccounts()
            push()
        case "handled":
            let sessions = (body["ids"] as? [String] ?? []).compactMap { index.facts[$0] }
            beforeHandled = attention.marks(of: sessions.map(\.id))
            sessions.forEach { attention.markHandled($0) }
            saveAttention()
            push()
        case "undoHandled":
            if let marks = beforeHandled { attention.restore(marks) }
            beforeHandled = nil
            saveAttention()
            push()
        case "switchAccount":
            if let id = body["id"] as? String { switchAccount(id) }
        case "openCCSwift":
            CCSwift.openApp()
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

    // MARK: new sessions

    /// Claude opens a new session's draft, in `folder` when there is one.
    private func newSession(in folder: String?) {
        var isFolder: ObjCBool = false
        if let folder, !FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) || !isFolder.boolValue {
            web.evaluateJavaScript("window.ST && ST.folderGone()")
            return
        }
        NSWorkspace.shared.open(ClaudeLink.newSession(in: folder))
    }

    /// The chosen folder goes back as ST.menuDone(request, path), or null.
    private func chooseFolder(request: String) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        let path = picker.runModal() == .OK ? picker.url?.path : nil
        web.evaluateJavaScript("window.ST && ST.menuDone(\(Self.jsString(request)), \(path.map(Self.jsString) ?? "null"))")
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
            item.isEnabled = spec["disabled"] as? Bool != true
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

// `--dump-status` prints each session's status as the panel would show it, for checking the rules
// against Claude's own view. It keeps nothing.
if CommandLine.arguments.contains("--dump-status") {
    var attention = (try? Data(contentsOf: Places.attention)).flatMap { try? JSONDecoder().decode(Attention.self, from: $0) } ?? Attention()
    let rows = SessionIndex(claudeData: Places.claudeData, transcripts: Places.transcripts)
        .read(exclude: CCSwift.settings().exclude, signedIn: nil, attention: &attention, claudeInFront: false) ?? []
    print(String(decoding: try JSONEncoder().encode(rows.sorted { $0.lastActivityAt > $1.lastActivityAt }), as: UTF8.self))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
