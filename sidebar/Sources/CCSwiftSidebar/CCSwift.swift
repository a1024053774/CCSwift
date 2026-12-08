import AppKit
import SidebarCore

/// Where things are: Claude's data, and CCSwift's state folder, which this panel shares.
enum Places {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static func folder(_ variable: String, _ usual: String) -> URL {
        ProcessInfo.processInfo.environment[variable].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(usual)
    }
    static let claudeData = folder("CC_SAME_USER_DATA", "Library/Application Support/Claude")
    static let state = folder("CC_SAME_STATE_DIR", "Library/Application Support/cc-same")
    static let transcripts = home.appendingPathComponent(".claude/projects")
    /// The newest plan usage a session reported (mods/ccswift-usage).
    static let liveUsage = state.appendingPathComponent("live-usage.json")
    /// The panel's width and whether it is folded; CCSwift folds it too.
    static let panel = state.appendingPathComponent("sidebar.json")
    static let attention = state.appendingPathComponent("sidebar-seen.json")
}

/// CCSwift, whose app this panel ships in: its settings, and its command line, which knows the
/// accounts and does the switching. The panel never touches a sign-in itself.
enum CCSwift {
    static let bundleID = "io.github.a1024053774.ccswift"
    /// CCSwift.app/Contents/Helpers holds both this app and the command line.
    private static let helper = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("cc-same")
    private static let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Settings: Decodable, Equatable {
        var sidePanel = false
        /// Hidden while another app is in front; otherwise the panel stays beside Claude's window.
        var sidePanelHides = true
        /// Claude's window makes room for the panel.
        var sidePanelMakesRoom = true
        var exclude: [String] = []
        enum CodingKeys: CodingKey { case sidePanel, sidePanelHides, sidePanelMakesRoom, exclude }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sidePanel = try c.decodeIfPresent(Bool.self, forKey: .sidePanel) ?? false
            sidePanelHides = try c.decodeIfPresent(Bool.self, forKey: .sidePanelHides) ?? true
            sidePanelMakesRoom = try c.decodeIfPresent(Bool.self, forKey: .sidePanelMakesRoom) ?? true
            exclude = try c.decodeIfPresent([String].self, forKey: .exclude) ?? []
        }
    }

    static func settings() -> Settings {
        (try? Data(contentsOf: Places.state.appendingPathComponent("config.json")))
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    /// `cc-same accounts --json`.
    struct Accounts: Codable {
        struct Usage: Codable { var at: Double; var fiveHour: Double?; var weekly: Double?; var resetsAt: [Double?]? }
        struct Account: Codable {
            var number: Int
            var account: String
            var email: String?
            var alias: String?
            var signedIn: Bool
            var switchable: Bool
            var stale: Bool
            var usage: Usage?
            var name: String { alias ?? email ?? String(account.prefix(8)) }
        }
        var signedIn: String?
        var accounts: [Account]
    }

    static func accounts(_ done: @escaping (Accounts?) -> Void) {
        run(["accounts", "--json"]) { status, out, _ in
            done(status == 0 ? try? JSONDecoder().decode(Accounts.self, from: out) : nil)
        }
    }

    /// Switch Claude to `account`. Claude quits and opens again, so this can take as long as Claude
    /// asks about work in progress. `done` gets what went wrong, or nil.
    static func switchTo(_ account: String, _ done: @escaping (String?) -> Void) {
        run(["switch", account, "--json"]) { status, _, err in
            done(status == 0 ? nil : err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func openApp() { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }

    private static func run(_ arguments: [String], _ done: @escaping (Int32, Data, String) -> Void) {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = helper
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = err
        DispatchQueue.global(qos: .userInitiated).async {
            do { try process.run() } catch {
                DispatchQueue.main.async { done(-1, Data(), error.localizedDescription) }
                return
            }
            // Both are a few lines, far below what a pipe holds.
            let output = out.fileHandleForReading.readDataToEndOfFile()
            let errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            DispatchQueue.main.async { done(process.terminationStatus, output, errors) }
        }
    }
}
