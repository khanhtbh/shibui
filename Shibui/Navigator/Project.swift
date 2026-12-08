import CoreServices
import Foundation

struct ProjectNode: Identifiable {
    let id: String
    let name: String
    let url: URL?
    let children: [ProjectNode]?
}

enum FolderReader {
    static let excluded = Set([".git", ".build", ".gradle", ".dart_tool", "node_modules", "build", "dist", "target", "Pods", "DerivedData", ".venv"])

    static func read(_ root: URL) throws -> [ProjectNode] {
        func children(_ directory: URL, depth: Int) throws -> [ProjectNode] {
            guard depth <= 32 else { throw ShibuiError.message("Folder nesting exceeds 32 levels. Open a smaller source folder.") }
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            var nodes: [ProjectNode] = []
            for url in entries.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                guard !excluded.contains(url.lastPathComponent) else { continue }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    nodes.append(ProjectNode(id: url.path, name: url.lastPathComponent, url: nil, children: try children(url, depth: depth + 1)))
                } else {
                    nodes.append(ProjectNode(id: url.path, name: url.lastPathComponent, url: url, children: nil))
                }
            }
            return nodes
        }
        return try children(root, depth: 0)
    }

}

/// Recursive FSEvents watch of the open folder, so files added outside the app (terminal, git,
/// Finder) show up in the navigator. One call per coalesced burst; changes that only touch
/// excluded folders (.git, node_modules, build output) are ignored.
final class FolderWatcher {
    private final class Handler {
        let base: String
        let onChange: @Sendable () -> Void
        init(base: String, onChange: @escaping @Sendable () -> Void) { self.base = base; self.onChange = onChange }
        func relevant(_ path: String) -> Bool {
            let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            return !relative.split(separator: "/").contains { FolderReader.excluded.contains(String($0)) }
        }
    }
    private let stream: FSEventStreamRef

    init?(root: URL, onChange: @escaping @Sendable () -> Void) {
        // FSEvents reports real paths (/private/var/...), so compare against the real root.
        let base = realpath(root.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? root.path
        // The stream owns the handler (released with the stream), so a late callback never
        // reaches a freed object.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Handler(base: base, onChange: onChange)).toOpaque(),
            retain: nil, release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let handler = Unmanaged<Handler>.fromOpaque(info!).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if list.contains(where: handler.relevant) { handler.onChange() }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "Shibui.FolderWatcher", qos: .utility))
        guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); return nil }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

enum ShibuiError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

/// Mutations never replace an existing item or create missing parent directories.
enum NavigatorFiles {
    static func destination(named name: String, in directory: URL) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw ShibuiError.message("Enter a single file or folder name.")
        }
        let url = directory.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw ShibuiError.message("An item named ‘\(name)’ already exists here.")
        }
        return url
    }

    static func create(named name: String, in directory: URL, folder: Bool) throws -> URL {
        let url = try destination(named: name, in: directory)
        if folder { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        else { try Data().write(to: url, options: .withoutOverwriting) }
        return url
    }

    static func relativePath(of item: URL, under ancestor: URL) -> [String]? {
        let parent = ancestor.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let path = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return path.starts(with: parent) ? Array(path.dropFirst(parent.count)) : nil
    }

    static func transfer(_ source: URL, into directory: URL, move: Bool) throws -> URL {
        guard relativePath(of: directory, under: source) == nil else {
            throw ShibuiError.message("A folder cannot be pasted into itself.")
        }
        let target = try destination(named: source.lastPathComponent, in: directory)
        if move { try FileManager.default.moveItem(at: source, to: target) }
        else { try FileManager.default.copyItem(at: source, to: target) }
        return target
    }
}

enum SourceFile {
    static func read(_ url: URL) throws -> (String, Data) {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ShibuiError.message("Only regular text files can be opened in the editor.")
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ShibuiError.message("Only valid UTF-8 source files are supported. The file was not changed.")
        }
        guard !text.contains("\0") else { throw ShibuiError.message("This appears to be a binary file and cannot be edited as text.") }
        return (text, data)
    }

    static func save(_ text: String, to url: URL, baseline: Data) throws -> Data {
        let resolved = url.resolvingSymlinksInPath()
        guard try Data(contentsOf: resolved) == baseline else {
            throw ShibuiError.message("The file changed on disk. Save was canceled to preserve both versions. Copy your edits before reopening the file.")
        }
        let data = Data(text.utf8)
        try data.write(to: resolved, options: .atomic)
        return data
    }
}
