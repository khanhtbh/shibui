import AppKit
import Foundation

/// Git integration. Every call runs `/usr/bin/git` with an argument array (never a shell
/// string), a fixed environment and a timeout, off the main thread. The only writes are the
/// user-initiated hunk actions (`applyHunk`): no commit, checkout, stash or config changes.
enum Git {
    /// Appearance-aware marker colors (system colors adapt to light, dark and Increase Contrast).
    enum Color {
        @MainActor static var added: NSColor { .systemGreen }
        @MainActor static var modified: NSColor { .systemBlue }
        @MainActor static var removed: NSColor { .systemRed }
    }

    enum LineChange: Equatable, Sendable {
        case added
        case modified
        /// Lines were removed immediately before this (1-based) line.
        case removedBefore
    }

    /// Per-line change markers keyed by 1-based line number in the working-tree file.
    struct LineMarks: Equatable, Sendable {
        var changes: [Int: LineChange] = [:]
        var isEmpty: Bool { changes.isEmpty }
        var added: Int { changes.values.filter { $0 == .added }.count }
        var modified: Int { changes.values.filter { $0 == .modified }.count }
        var removed: Int { changes.values.filter { $0 == .removedBefore }.count }
    }

    enum FileState: Equatable, Sendable {
        case clean, modified, added, deleted, renamed, untracked, conflicted, ignored
        var badge: String {
            switch self {
            case .clean, .ignored: ""
            case .modified: "M"
            case .added: "A"
            case .deleted: "D"
            case .renamed: "R"
            case .untracked: "U"
            case .conflicted: "!"
            }
        }
    }

    struct Snapshot: Equatable, Sendable {
        var root: URL
        var branch: String
        var detached: Bool
        var ahead: Int
        var behind: Int
        /// Standardized absolute path -> state. Directories get the strongest state of their children.
        var states: [String: FileState]
        /// Paths git reported itself, as opposed to folders that inherit a state.
        var entries: Set<String> = []
        var changedCount: Int { states.values.filter { $0 != .clean && $0 != .ignored }.count }
    }

    struct BlameLine: Equatable, Sendable {
        let commit: String
        let author: String
        let date: Date
        let summary: String
        var isUncommitted: Bool { commit.allSatisfy { $0 == "0" } }
    }

    // MARK: Pure parsers (unit tested)

    /// Parses `git diff -U0` hunk headers into per-line marks for the new file.
    /// `@@ -a,b +c,d @@`: b == 0 is a pure addition, d == 0 a pure removal, otherwise a modification.
    static func parseDiffMarks(_ diff: String) -> LineMarks {
        var marks = LineMarks()
        for line in diff.split(separator: "\n", omittingEmptySubsequences: true) where line.hasPrefix("@@") {
            guard let (_, oldCount, newStart, newCount) = hunkHeader(line) else { continue }
            if newCount == 0 {
                // Removal sits between lines: mark the line that follows it (clamped to line 1).
                marks.changes[max(1, newStart + 1)] = marks.changes[max(1, newStart + 1)] ?? .removedBefore
            } else {
                let kind: LineChange = oldCount == 0 ? .added : .modified
                for number in newStart..<(newStart + newCount) { marks.changes[number] = kind }
            }
        }
        return marks
    }

    /// The file header plus the single `-U0` hunk covering a 1-based working-tree line, as a patch
    /// `git apply --unidiff-zero` accepts. A removal hunk matches the line after it, like its mark.
    static func hunkPatch(_ diff: String, line: Int) -> String? {
        var lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        var header: [Substring] = [], hunks: [[Substring]] = []
        for text in lines {
            if text.hasPrefix("@@") { hunks.append([text]) }
            else if hunks.isEmpty { header.append(text) }
            else { hunks[hunks.count - 1].append(text) }
        }
        guard header.contains(where: { $0.hasPrefix("+++ ") }) else { return nil }
        for hunk in hunks {
            guard let (_, _, start, count) = hunkHeader(hunk[0]) else { continue }
            let hit = count == 0 ? max(1, start + 1) == line : (start..<(start + count)).contains(line)
            if hit { return (header + hunk).joined(separator: "\n") + "\n" }
        }
        return nil
    }

    private static func hunkHeader(_ line: Substring) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
        // "@@ -12,3 +14,5 @@ optional context"
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func range(_ text: Substring) -> (Int, Int)? {
            let pair = text.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = pair.first.flatMap({ Int($0) }) else { return nil }
            let count = pair.count > 1 ? Int(pair[1]) : 1
            guard let count else { return nil }
            return (start, count)
        }
        guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1)
    }

    struct DiffLine: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case hunk, context, added, removed, note }
        let kind: Kind
        /// 1-based line numbers in HEAD and the working tree (a hunk row carries both starts).
        let old: Int?
        let new: Int?
        let text: String
    }

    /// Parses unified diff output into display rows. File headers are dropped; binary-file and
    /// "No newline at end of file" lines become notes.
    static func parseDiff(_ diff: String) -> [DiffLine] {
        var rows: [DiffLine] = []
        var old = 0, new = 0, inHunk = false
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@"), let header = hunkHeader(line) {
                inHunk = true
                old = header.oldStart; new = header.newStart
                // A zero-count side starts one line before its first row.
                if header.oldCount == 0 { old += 1 }
                if header.newCount == 0 { new += 1 }
                rows.append(DiffLine(kind: .hunk, old: old, new: new, text: String(line)))
            } else if !inHunk || line.hasPrefix("diff ") {
                inHunk = false
                if line.hasPrefix("Binary files") { rows.append(DiffLine(kind: .note, old: nil, new: nil, text: "Binary file changed")) }
            } else if line.hasPrefix("+") {
                rows.append(DiffLine(kind: .added, old: nil, new: new, text: String(line.dropFirst()))); new += 1
            } else if line.hasPrefix("-") {
                rows.append(DiffLine(kind: .removed, old: old, new: nil, text: String(line.dropFirst()))); old += 1
            } else if line.hasPrefix(" ") {
                rows.append(DiffLine(kind: .context, old: old, new: new, text: String(line.dropFirst()))); old += 1; new += 1
            } else if line.hasPrefix("\\") {
                rows.append(DiffLine(kind: .note, old: nil, new: nil, text: String(line.dropFirst(2))))
            }
        }
        return rows
    }

    /// Parses `git status --porcelain=v2 -z --branch` output.
    static func parseStatus(_ output: String, root: URL) -> Snapshot {
        var snapshot = Snapshot(root: root, branch: "", detached: false, ahead: 0, behind: 0, states: [:])
        // With -z, entries are NUL separated; renames carry an extra NUL-separated original path.
        let fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        func record(_ relative: String, _ state: FileState) {
            var url = root.appendingPathComponent(relative).standardizedFileURL
            snapshot.states[url.path] = state
            snapshot.entries.insert(url.path)
            // Propagate to ancestors up to (excluding) the root, keeping the strongest state.
            while url.path.count > root.standardizedFileURL.path.count {
                url = url.deletingLastPathComponent()
                guard url.path != root.standardizedFileURL.path else { break }
                if (snapshot.states[url.path].map(rank) ?? 0) < rank(state) { snapshot.states[url.path] = state }
            }
        }
        while index < fields.count {
            let entry = fields[index]
            index += 1
            if entry.hasPrefix("# branch.head ") {
                let head = String(entry.dropFirst("# branch.head ".count))
                snapshot.detached = head == "(detached)"
                snapshot.branch = snapshot.detached ? "detached" : head
            } else if entry.hasPrefix("# branch.ab ") {
                for token in entry.dropFirst("# branch.ab ".count).split(separator: " ") {
                    if token.hasPrefix("+") { snapshot.ahead = Int(token.dropFirst()) ?? 0 }
                    if token.hasPrefix("-") { snapshot.behind = Int(token.dropFirst()) ?? 0 }
                }
            } else if entry.hasPrefix("1 ") {
                // 1 XY sub mH mI mW hH hI path   (path may contain spaces: take the 9th field onward)
                let parts = entry.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                if parts.count == 9 { record(String(parts[8]), state(xy: String(parts[1]))) }
            } else if entry.hasPrefix("2 ") {
                let parts = entry.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                if parts.count == 10 { record(String(parts[9]), .renamed) }
                index += 1 // skip the original path
            } else if entry.hasPrefix("u ") {
                let parts = entry.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                if parts.count == 11 { record(String(parts[10]), .conflicted) }
            } else if entry.hasPrefix("? ") {
                record(String(entry.dropFirst(2)), .untracked)
            } else if entry.hasPrefix("! ") {
                record(String(entry.dropFirst(2)), .ignored)
            }
        }
        return snapshot
    }

    private static func rank(_ state: FileState) -> Int {
        switch state {
        case .conflicted: 5
        case .deleted: 4
        case .modified, .renamed: 3
        case .added: 2
        case .untracked: 1
        case .clean, .ignored: 0
        }
    }

    private static func state(xy: String) -> FileState {
        let chars = Array(xy)
        guard chars.count == 2 else { return .modified }
        if chars.contains("D") { return .deleted }
        if chars[0] == "A" { return .added }
        return .modified
    }

    /// Parses `git blame --porcelain` for a single line.
    static func parseBlame(_ output: String) -> BlameLine? {
        var commit = "", author = "", summary = ""
        var time: TimeInterval = 0
        var first = true
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if first {
                commit = String(line.split(separator: " ").first ?? "")
                first = false
            } else if line.hasPrefix("author ") { author = String(line.dropFirst(7)) }
            else if line.hasPrefix("author-time ") { time = TimeInterval(line.dropFirst(12)) ?? 0 }
            else if line.hasPrefix("summary ") { summary = String(line.dropFirst(8)) }
        }
        guard !commit.isEmpty else { return nil }
        return BlameLine(commit: commit, author: author, date: Date(timeIntervalSince1970: time), summary: summary)
    }

    // MARK: Process execution

    struct Failure: Error, Equatable { let message: String }

    /// Runs git with a bounded output size and wall-clock limit. Returns stdout on exit 0 (or any
    /// exit code listed in `allowed`), otherwise throws a short message with no repository content.
    static func run(_ arguments: [String], in directory: URL, allowed: Set<Int32> = [0],
                    timeout: TimeInterval = 8, limit: Int = 4_000_000) async throws -> String {
        try await Task.detached(priority: .utility) {
            try runBlocking(arguments, in: directory, allowed: allowed, timeout: timeout, limit: limit)
        }.value
    }

    static func runBlocking(_ arguments: [String], in directory: URL, allowed: Set<Int32>,
                            timeout: TimeInterval, limit: Int) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { throw Failure(message: "git is not installed.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // -c core.fsmonitor=false / --no-optional-locks keep reads from touching the repository.
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotepath=off"] + arguments
        process.currentDirectoryURL = directory
        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_PAGER": "cat", "GIT_EXTERNAL_DIFF": "", "HOME": NSHomeDirectory()
        ]
        environment["GIT_CONFIG_NOSYSTEM"] = "0"
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure(message: "Could not start git.") }

        var data = Data()
        let reader = DispatchQueue(label: "Shibui.Git.read")
        let done = DispatchSemaphore(value: 0)
        reader.async {
            let handle = out.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
            }
            done.signal()
        }
        let deadline = DispatchTime.now() + timeout
        if done.wait(timeout: deadline) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            throw Failure(message: "git took too long.")
        }
        process.waitUntilExit()
        guard allowed.contains(process.terminationStatus) else { throw Failure(message: "git exited with status \(process.terminationStatus).") }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Queries

    /// The repository root containing `directory`, or nil when it is not inside a work tree.
    static func root(for directory: URL) async -> URL? {
        guard let output = try? await run(["rev-parse", "--show-toplevel"], in: directory, timeout: 4) else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    }

    /// The directory holding HEAD, the index and refs. Resolves worktrees and submodules, where
    /// `.git` is a file pointing elsewhere.
    static func gitDirectory(for root: URL) async -> URL? {
        guard let output = try? await run(["rev-parse", "--absolute-git-dir"], in: root, timeout: 4) else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    static func status(root: URL) async throws -> Snapshot {
        let output = try await run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: root)
        return parseStatus(output, root: root)
    }

    /// Working-tree changes of one file against HEAD (staged and unstaged together).
    /// Untracked files are all additions; files unknown to HEAD in a repo with no commits likewise.
    static func lineMarks(for file: URL, root: URL, untracked: Bool, lineCount: Int) async throws -> LineMarks {
        if untracked {
            var marks = LineMarks()
            for number in 1...max(1, lineCount) { marks.changes[number] = .added }
            return marks
        }
        let relative = relativePath(file, root: root)
        let diff = try await run(["diff", "--no-color", "--no-ext-diff", "-U0", "HEAD", "--", relative], in: root, allowed: [0, 1])
        return parseDiffMarks(diff)
    }

    /// Stages (index <- working tree) or discards (working tree <- index) the unstaged hunk that
    /// covers `line`. Staged-only changes are left alone: discard never touches the index.
    static func applyHunk(file: URL, root: URL, line: Int, stage: Bool, untracked: Bool) async throws {
        let relative = relativePath(file, root: root)
        if untracked {
            guard stage else { throw Failure(message: "This file is untracked. Move it to the Trash to discard it.") }
            _ = try await run(["add", "--", relative], in: root)
            return
        }
        // Fixed prefixes: a user's diff.noprefix / mnemonicPrefix would otherwise break `apply`.
        let diff = try await run(["diff", "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/",
                                  "-U0", "--", relative], in: root, allowed: [0, 1])
        guard let patch = hunkPatch(diff, line: line) else {
            throw Failure(message: stage ? "This change is already staged." : "Only staged changes are here. Unstage them before discarding.")
        }
        let patchFile = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-hunk-\(UUID().uuidString).patch")
        try Data(patch.utf8).write(to: patchFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: patchFile) }
        _ = try await run(["apply", "--unidiff-zero", "--whitespace=nowarn"] + (stage ? ["--cached"] : ["--reverse"])
                          + [patchFile.path], in: root)
    }

    /// The working-tree file against HEAD (staged and unstaged together), as unified diff text.
    /// Untracked files, and files in a repository without commits, diff against an empty file.
    static func diff(for file: URL, root: URL, untracked: Bool) async throws -> String {
        let relative = relativePath(file, root: root)
        let base = ["diff", "--no-color", "--no-ext-diff", "-M"]
        let empty = base + ["--no-index", "--", "/dev/null", relative]
        if untracked { return try await run(empty, in: root, allowed: [0, 1]) }
        do { return try await run(base + ["HEAD", "--", relative], in: root, allowed: [0, 1]) }
        catch { return try await run(empty, in: root, allowed: [0, 1]) }
    }

    /// The file's content at HEAD, or nil when it is not tracked there.
    static func headContent(for file: URL, root: URL) async -> String? {
        let relative = relativePath(file, root: root)
        return try? await run(["show", "HEAD:" + relative], in: root, timeout: 6)
    }

    static func blame(file: URL, root: URL, line: Int) async -> BlameLine? {
        let relative = relativePath(file, root: root)
        guard let output = try? await run(["blame", "--porcelain", "-L", "\(line),\(line)", "--", relative], in: root, timeout: 6) else { return nil }
        return parseBlame(output)
    }

    static func relativePath(_ file: URL, root: URL) -> String {
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        var base = root.standardizedFileURL.path
        if !base.hasSuffix("/") { base += "/" }
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }
}


/// Watches the places git writes when something changes: the git directory (index, HEAD and their
/// lock-file renames, which is how every add, commit, checkout and reset lands), the local branch
/// refs, and each remote's refs (fetch and push move ahead/behind). Directory-level events only,
/// so it never reads repository contents and cannot loop on our own read-only git calls.
final class GitWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Shibui.GitWatcher", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []

    init(gitDirectory: URL, onEvent: @escaping @Sendable () -> Void) {
        var paths = [gitDirectory, gitDirectory.appendingPathComponent("refs/heads")]
        let remotes = gitDirectory.appendingPathComponent("refs/remotes")
        if let names = try? FileManager.default.contentsOfDirectory(atPath: remotes.path) {
            paths += names.map { remotes.appendingPathComponent($0) }
        }
        for url in paths {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .link, .extend], queue: queue)
            source.setEventHandler(handler: onEvent)
            source.setCancelHandler { close(descriptor) }
            source.resume()
            sources.append(source)
        }
    }

    var watchedCount: Int { sources.count }

    func cancel() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    deinit { cancel() }
}
