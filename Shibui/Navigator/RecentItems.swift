import Foundation
import Observation

/// Persistent most-recent-first lists of opened files and folders, stored as plain paths in
/// UserDefaults (the app is not sandboxed, so no security-scoped bookmarks are needed).
/// Paths are normalised like `Workspace.load`, de-duplicated, capped, and pruned when missing.
struct RecentItems {
    enum Kind: String, CaseIterable {
        case file = "recent.files"
        case folder = "recent.folders"
    }

    var defaults: UserDefaults = .standard
    var fileManager: FileManager = .default
    var limit = 10

    static func normalized(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Existing entries, newest first. Missing paths are dropped and the stored list is trimmed.
    func urls(_ kind: Kind) -> [URL] {
        let stored = defaults.stringArray(forKey: kind.rawValue) ?? []
        let live = stored.filter { fileManager.fileExists(atPath: $0) }
        if live.count != stored.count { defaults.set(live, forKey: kind.rawValue) }
        return live.map { URL(fileURLWithPath: $0, isDirectory: kind == .folder) }
    }

    func note(_ url: URL, _ kind: Kind) {
        let path = Self.normalized(url)
        guard fileManager.fileExists(atPath: path) else { return }
        var list = (defaults.stringArray(forKey: kind.rawValue) ?? []).filter { $0 != path }
        list.insert(path, at: 0)
        defaults.set(Array(list.prefix(max(1, limit))), forKey: kind.rawValue)
    }

    func clear(_ kind: Kind) { defaults.removeObject(forKey: kind.rawValue) }
}

/// Observable wrapper so menus and the empty state refresh when the lists change.
@MainActor @Observable final class RecentStore {
    static let shared = RecentStore()

    private(set) var files: [URL] = []
    private(set) var folders: [URL] = []
    @ObservationIgnored private let items: RecentItems

    init(items: RecentItems = RecentItems()) {
        self.items = items
        reload()
    }

    func reload() {
        let newFiles = items.urls(.file), newFolders = items.urls(.folder)
        if files != newFiles { files = newFiles }
        if folders != newFolders { folders = newFolders }
    }

    func note(_ url: URL, _ kind: RecentItems.Kind) {
        items.note(url, kind)
        reload()
    }

    func clear(_ kind: RecentItems.Kind) {
        items.clear(kind)
        reload()
    }
}
