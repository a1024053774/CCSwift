import Foundation

/// The tree's layout (folders, colours, filings), kept in the same file the session-tree Mod
/// keeps it in, so the panel and the Mod show one tree. The Mod's file is
/// ~/.claude/plugins/store/session-tree_<marketplace>-<hash>.json with the layout under
/// "config"; every other key in it is the Mod's and is left as it is.
final class TreeStore {
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/plugins/store")

    /// The Mod's store file: the newest session-tree_* file, else a new one the Mod will not read.
    func file() -> URL {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let mine = files.filter { $0.lastPathComponent.hasPrefix("session-tree_") && $0.pathExtension == "json" }
        let newest = mine.max { a, b in
            let ma = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let mb = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return ma < mb
        }
        return newest ?? Self.dir.appendingPathComponent("session-tree_app.json")
    }

    /// The layout as JSON text, or "null" when there is none yet.
    func readConfig() -> String {
        guard let data = try? Data(contentsOf: file()),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let config = obj["config"],
              let out = try? JSONSerialization.data(withJSONObject: config) else { return "null" }
        return String(decoding: out, as: UTF8.self)
    }

    /// Replaces the layout, keeping the file's other keys. Written atomically.
    func writeConfig(_ config: Any) {
        let url = file()
        var obj = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        obj["config"] = config
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The panel's own settings: whether it is folded (CCSwift's menu changes that too), its width.
struct PanelSettings: Codable, Equatable {
    var collapsed: Bool = false
    var width: Double = 320

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 320
    }

    static func load() -> PanelSettings {
        (try? Data(contentsOf: Places.panel)).flatMap { try? JSONDecoder().decode(PanelSettings.self, from: $0) } ?? PanelSettings()
    }

    func save() {
        try? FileManager.default.createDirectory(at: Places.state, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: Places.panel, options: .atomic) }
    }
}

/// Calls back (on the main queue, at most every 250 ms) when anything under the given folders
/// changes. File events from the system, no timer.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void
    private var pending = false

    init(paths: [String], onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().fire()
        }
        stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    private func fire() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.pending = false
            self?.onChange()
        }
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}
