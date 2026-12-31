import Foundation
import Observation
import SwiftUI

/// Main-actor state for the git features. All git work happens in `Git` off the main thread;
/// stale results are dropped with a generation token so a slow earlier query can never overwrite
/// a newer one, and a folder switch discards everything.
@MainActor @Observable final class GitModel {
    private(set) var snapshot: Git.Snapshot?
    /// Standardized path -> marks for open, saved files.
    private(set) var marks: [String: Git.LineMarks] = [:]
    private(set) var blame: Git.BlameLine?
    private(set) var blameLine = 0
    /// Set when git is unavailable or the folder is not a repository; no UI is shown then.
    private(set) var unavailable = true

    /// Called once the repository root is known, so work requested earlier (a file opened while
    /// the root lookup was still running) is not lost.
    @ObservationIgnored var onReady: (@MainActor () -> Void)?
    /// Called (debounced) when git itself changed on disk: a commit, checkout, add, reset, fetch...
    /// made in the terminal or another tool, which no app event would otherwise announce.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    @ObservationIgnored private var watcher: GitWatcher?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var searching = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var marksTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var blameTask: Task<Void, Never>?

    var branchLabel: String? {
        guard let snapshot, !unavailable else { return nil }
        var label = snapshot.branch.isEmpty ? "HEAD" : snapshot.branch
        if snapshot.ahead > 0 { label += " ↑\(snapshot.ahead)" }
        if snapshot.behind > 0 { label += " ↓\(snapshot.behind)" }
        return label
    }

    func state(of url: URL?) -> Git.FileState {
        guard let url, let snapshot else { return .clean }
        return snapshot.states[url.standardizedFileURL.path] ?? .clean
    }

    /// Changed files git reported (not the folders that inherit their state), sorted by path.
    var changedFiles: [(url: URL, state: Git.FileState)] {
        guard let snapshot, !unavailable else { return [] }
        return snapshot.entries.compactMap { path in
            guard let state = snapshot.states[path], state != .clean, state != .ignored else { return nil }
            return (URL(fileURLWithPath: path), state)
        }.sorted { $0.url.path < $1.url.path }
    }

    /// Bumped after every successful status read, so views can reload work that git state feeds.
    private(set) var statusVersion = 0

    func diff(for url: URL) async throws -> [Git.DiffLine] {
        guard let root, !unavailable else { throw Git.Failure(message: "This folder is not a git repository.") }
        let text = try await Git.diff(for: url, root: root, untracked: state(of: url) == .untracked)
        return await Task.detached(priority: .userInitiated) { Git.parseDiff(text) }.value
    }

    func marks(for url: URL?) -> Git.LineMarks {
        guard let url else { return Git.LineMarks() }
        return marks[url.resolvingSymlinksInPath().standardizedFileURL.path] ?? Git.LineMarks()
    }

    /// Point the model at a newly opened folder. Passing nil clears everything.
    func reset(folder: URL?) {
        generation = UUID()
        statusTask?.cancel(); blameTask?.cancel(); changeTask?.cancel()
        watcher?.cancel(); watcher = nil
        marksTasks.values.forEach { $0.cancel() }
        marksTasks.removeAll()
        snapshot = nil; marks = [:]; blame = nil; blameLine = 0
        root = nil; unavailable = true
        self.folder = folder
        guard let folder else { return }
        let token = generation
        searching = true
        statusTask = Task { [weak self] in
            let found = await Git.root(for: folder)
            guard let self, self.generation == token else { return }
            self.searching = false
            guard let found, !Task.isCancelled else { return }
            self.root = found
            self.unavailable = false
            if let directory = await Git.gitDirectory(for: found), self.generation == token {
                self.watcher = GitWatcher(gitDirectory: directory) { [weak self] in
                    Task { @MainActor [weak self] in self?.gitChanged(token: token) }
                }
            }
            await self.refreshStatus(token: token)
            guard !Task.isCancelled, self.generation == token else { return }
            self.onReady?()
        }
    }

    /// Refresh branch + file states, then the marks of the given open documents.
/// Coalesces the burst of events one git command produces (lock file, rename, ref update) into a
    /// single refresh shortly after the last one.
    private func gitChanged(token: UUID) {
        guard generation == token else { return }
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.onChange?()
        }
    }

    func refresh(documents: [(url: URL, lineCount: Int)]) {
        // Not a repository yet (or git was missing): look again, so a later `git init` is picked up.
        if root == nil, let folder, !searching { reset(folder: folder); return }
        guard let root, !unavailable else { return }
        let token = generation
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshStatus(token: token)
            guard !Task.isCancelled, self.generation == token else { return }
            for document in documents { self.refreshMarks(url: document.url, lineCount: document.lineCount, root: root, token: token) }
        }
    }

    func refreshMarks(url: URL, lineCount: Int) {
        guard let root, !unavailable else { return }
        refreshMarks(url: url, lineCount: lineCount, root: root, token: generation)
    }

    private func refreshStatus(token: UUID) async {
        guard let root else { return }
        do {
            let result = try await Git.status(root: root)
            guard !Task.isCancelled, generation == token else { return }
            if snapshot != result { snapshot = result }
            statusVersion &+= 1
        } catch {
            guard generation == token else { return }
            // A transient failure keeps the previous snapshot; a missing repository clears it.
            if (error as? Git.Failure)?.message == "git is not installed." { unavailable = true; snapshot = nil }
        }
    }

    private func refreshMarks(url: URL, lineCount: Int, root: URL, token: UUID) {
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        marksTasks[key]?.cancel()
        let untracked = (snapshot?.states[url.standardizedFileURL.path] ?? .clean) == .untracked
        marksTasks[key] = Task { [weak self] in
            let result = try? await Git.lineMarks(for: url, root: root, untracked: untracked, lineCount: lineCount)
            guard !Task.isCancelled, let self, self.generation == token else { return }
            let value = result ?? Git.LineMarks()
            if self.marks[key] != value { self.marks[key] = value }
        }
    }

    func applyHunk(file: URL, line: Int, stage: Bool) async throws {
        guard let root, !unavailable else { throw Git.Failure(message: "This folder is not a git repository.") }
        try await Git.applyHunk(file: file, root: root, line: line, stage: stage, untracked: state(of: file) == .untracked)
    }

    func forget(url: URL?) {
        guard let url else { return }
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        marksTasks[key]?.cancel(); marksTasks[key] = nil
        marks[key] = nil
    }

    /// Blame for the caret line. Skipped for unsaved/untracked files where it cannot be accurate.
    func loadBlame(file: URL?, line: Int, dirty: Bool) {
        blameTask?.cancel()
        guard let root, !unavailable, let file, !dirty, state(of: file) != .untracked else {
            blame = nil; blameLine = 0; return
        }
        let token = generation
        blameTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = await Git.blame(file: file, root: root, line: line)
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.blame = result
            self.blameLine = line
        }
    }
}

/// A one-letter git state badge (M, A, D, R, U, !) shown beside file names. The letter, not only
/// the colour, carries the state, and VoiceOver reads the full word.
struct GitBadge: View {
    let state: Git.FileState

    var body: some View {
        if !state.badge.isEmpty {
            Text(state.badge)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(nsColor: color))
                .accessibilityLabel(Self.word(state))
                .help(Self.word(state))
        }
    }

    private var color: NSColor {
        switch state {
        case .added, .untracked: Git.Color.added
        case .deleted, .conflicted: Git.Color.removed
        default: Git.Color.modified
        }
    }

    static func word(_ state: Git.FileState) -> String {
        switch state {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .untracked: "Untracked"
        case .conflicted: "Merge conflict"
        case .clean, .ignored: ""
        }
    }
}

/// Thin footer on the document card: branch, this file's change counts and blame for the caret line.
/// Also shows the caret's line and column for editable documents, in or out of a repository.
struct GitStatusBar: View {
    let git: GitModel
    let document: EditorDocument?
    /// The card colour. Opaque on purpose: the AppKit editor above can paint slightly past its
    /// frame, and an opaque footer keeps that from showing through.
    var fill: Color = .clear

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        let caret = document?.isEditable == true ? document?.caret : nil
        if git.branchLabel != nil || caret != nil {
            let marks = git.marks(for: document?.fileURL)
            let state = git.state(of: document?.fileURL)
            VStack(spacing: 0) {
                Divider().opacity(0.6)
                HStack(spacing: 10) {
                    if let branch = git.branchLabel {
                        Label(branch, systemImage: "arrow.triangle.branch")
                            .labelStyle(.titleAndIcon).lineLimit(1)
                            .accessibilityLabel("Git branch \(branch)")
                    }
                    if state == .untracked {
                        Text("Untracked").foregroundStyle(Color(nsColor: Git.Color.added))
                    } else if !marks.isEmpty {
                        HStack(spacing: 6) {
                            if marks.added > 0 { Text("+\(marks.added)").foregroundStyle(Color(nsColor: Git.Color.added)) }
                            if marks.modified > 0 { Text("~\(marks.modified)").foregroundStyle(Color(nsColor: Git.Color.modified)) }
                            if marks.removed > 0 { Text("−\(marks.removed)").foregroundStyle(Color(nsColor: Git.Color.removed)) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(marks.added) added, \(marks.modified) modified, \(marks.removed) removed hunks since HEAD")
                        Text("vs HEAD").help("Gutter marks compare the saved file with the last commit")
                    }
                    Spacer(minLength: 8)
                    if let blame = git.blame, document?.dirty == false {
                        Text(blameText(blame)).lineLimit(1).truncationMode(.tail)
                            .help("\(blame.commit.prefix(8)) · \(blame.summary)")
                            .accessibilityLabel("Last change on line \(git.blameLine): \(blameText(blame))")
                    }
                    if let caret {
                        Text("Ln \(caret.line), Col \(caret.column)").monospacedDigit().fixedSize()
                            .accessibilityLabel("Line \(caret.line), column \(caret.column)")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).frame(height: 24)
            }
            .background(fill)
        }
    }

    private func blameText(_ blame: Git.BlameLine) -> String {
        if blame.isUncommitted { return "Not committed yet" }
        let when = Self.relative.localizedString(for: blame.date, relativeTo: Date())
        return "\(blame.author), \(when) · \(blame.summary)"
    }
}
