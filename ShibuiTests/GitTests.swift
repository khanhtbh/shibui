import Foundation
import Testing
@testable import Shibui

@Suite(.serialized)
struct GitTests {
    // MARK: Parsers

    @Test func diffHunksBecomeAddedModifiedAndRemovedMarks() {
        let diff = """
        diff --git a/a.swift b/a.swift
        --- a/a.swift
        +++ b/a.swift
        @@ -3,0 +4,2 @@ func f()
        +new one
        +new two
        @@ -10,2 +12,2 @@
        -old
        +changed
        @@ -20,3 +22,0 @@
        -gone
        """
        let marks = Git.parseDiffMarks(diff)
        #expect(marks.changes[4] == .added && marks.changes[5] == .added)
        #expect(marks.changes[12] == .modified && marks.changes[13] == .modified)
        // Removal after new line 22 is shown on the line that follows it.
        #expect(marks.changes[23] == .removedBefore)
        #expect(marks.added == 2 && marks.modified == 2 && marks.removed == 1)
    }

    @Test func singleLineHunksOmitTheCount() {
        // "+7" means one line, "-7" one line; "+0,0" at file start removes before line 1.
        let marks = Git.parseDiffMarks("@@ -7 +7 @@\n-a\n+b\n@@ -1,2 +0,0 @@\n-x\n-y\n")
        #expect(marks.changes[7] == .modified)
        #expect(marks.changes[1] == .removedBefore)
    }

    @Test func garbageDiffProducesNoMarks() {
        #expect(Git.parseDiffMarks("").isEmpty)
        #expect(Git.parseDiffMarks("@@ nonsense @@\nrandom text\n").isEmpty)
        #expect(Git.parseDiffMarks("@@ -a,b +c,d @@").isEmpty)
    }

    @Test func statusParsesBranchStatesRenamesAndPathsWithSpaces() {
        let root = URL(fileURLWithPath: "/repo")
        let entries = [
            "# branch.oid abc", "# branch.head main", "# branch.upstream origin/main", "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 aaa bbb Sources/App/Edited File.swift",
            "1 A. N... 000000 100644 100644 000 bbb Sources/New.swift",
            "1 .D N... 100644 100644 000000 aaa bbb Old.swift",
            "2 R. N... 100644 100644 100644 aaa bbb R100 Renamed.swift", "Before.swift",
            "u UU N... 100644 100644 100644 100644 a b c Conflict.swift",
            "? Untracked.txt", "! ignored.log"
        ]
        let snapshot = Git.parseStatus(entries.joined(separator: "\0") + "\0", root: root)
        #expect(snapshot.branch == "main" && !snapshot.detached)
        #expect(snapshot.ahead == 2 && snapshot.behind == 1)
        #expect(snapshot.states["/repo/Sources/App/Edited File.swift"] == .modified)
        #expect(snapshot.states["/repo/Sources/New.swift"] == .added)
        #expect(snapshot.states["/repo/Old.swift"] == .deleted)
        #expect(snapshot.states["/repo/Renamed.swift"] == .renamed)
        #expect(snapshot.states["/repo/Before.swift"] == nil, "the rename's original path must be skipped, not parsed as an entry")
        #expect(snapshot.states["/repo/Conflict.swift"] == .conflicted)
        #expect(snapshot.states["/repo/Untracked.txt"] == .untracked)
        // Folders carry the strongest state beneath them; the root itself is not marked.
        #expect(snapshot.states["/repo/Sources/App"] == .modified)
        #expect(snapshot.states["/repo/Sources"] == .modified)
        #expect(snapshot.states["/repo"] == nil)
        #expect(snapshot.changedCount == snapshot.states.values.filter { $0 != .ignored }.count)
    }

    @Test func detachedHeadIsLabelled() {
        let snapshot = Git.parseStatus("# branch.head (detached)\0", root: URL(fileURLWithPath: "/r"))
        #expect(snapshot.detached && snapshot.branch == "detached")
    }

    @Test func blameParsesPorcelainAndRecognisesUncommittedLines() {
        let committed = """
        1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b 4 4 1
        author Ada Lovelace
        author-mail <ada@example.com>
        author-time 1700000000
        summary Fix the engine
        filename a.swift
        \tlet x = 1
        """
        let line = Git.parseBlame(committed)
        #expect(line?.author == "Ada Lovelace" && line?.summary == "Fix the engine")
        #expect(line?.date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(line?.isUncommitted == false)
        let pending = "0000000000000000000000000000000000000000 1 1 1\nauthor Not Committed Yet\nauthor-time 0\nsummary Version of a.swift\n"
        #expect(Git.parseBlame(pending)?.isUncommitted == true)
        #expect(Git.parseBlame("") == nil)
    }

    @Test func relativePathStaysInsideTheRepository() {
        let root = URL(fileURLWithPath: "/repo")
        #expect(Git.relativePath(URL(fileURLWithPath: "/repo/Sources/a.swift"), root: root) == "Sources/a.swift")
        // A sibling that merely shares the prefix must not be treated as inside the root.
        #expect(Git.relativePath(URL(fileURLWithPath: "/repository/a.swift"), root: root) == "/repository/a.swift")
    }

    // MARK: Real git

    /// Creates a repository in a temporary folder; returns nil when git is unavailable.
    private func makeRepository() throws -> URL? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-git-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let real = directory.resolvingSymlinksInPath()
        func git(_ arguments: [String]) throws {
            _ = try Git.runBlocking(["-c", "user.name=Test", "-c", "user.email=test@example.com",
                                     "-c", "commit.gpgsign=false"] + arguments,
                                    in: real, allowed: [0], timeout: 10, limit: 100_000)
        }
        try git(["init", "-q", "-b", "main"])
        try "one\ntwo\nthree\nfour\nfive\n".write(to: real.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git(["add", "a.txt"])
        try git(["commit", "-q", "-m", "first commit"])
        return real
    }

    @Test func realRepositoryReportsBranchMarksBlameAndUntracked() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let file = repo.appendingPathComponent("a.txt")

        #expect(await Git.root(for: repo) == repo)
        #expect(await Git.root(for: FileManager.default.temporaryDirectory.appendingPathComponent("shibui-not-a-repo-\(UUID().uuidString)")) == nil)

        var snapshot = try await Git.status(root: repo)
        #expect(snapshot.branch == "main" && snapshot.changedCount == 0)

        // Modify line 2, delete line 4, add a line at the end.
        try "one\nTWO\nthree\nfive\nsix\n".write(to: file, atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        snapshot = try await Git.status(root: repo)
        #expect(snapshot.states[file.path] == .modified)
        #expect(snapshot.states[repo.appendingPathComponent("b.txt").path] == .untracked)

        let marks = try await Git.lineMarks(for: file, root: repo, untracked: false, lineCount: 5)
        #expect(marks.changes[2] == .modified)
        #expect(marks.changes[4] == .removedBefore)
        #expect(marks.changes[5] == .added)

        let untracked = try await Git.lineMarks(for: repo.appendingPathComponent("b.txt"), root: repo, untracked: true, lineCount: 2)
        #expect(untracked.added == 2)

        #expect(await Git.headContent(for: file, root: repo) == "one\ntwo\nthree\nfour\nfive\n")
        let blame = await Git.blame(file: file, root: repo, line: 1)
        #expect(blame?.summary == "first commit" && blame?.author == "Test" && blame?.isUncommitted == false)
    }

    @Test func hunkPatchPicksOnlyTheHunkCoveringTheLine() {
        let diff = "diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -2 +2 @@\n-two\n+TWO\n@@ -4 +3,0 @@\n-four\n"
        #expect(Git.hunkPatch(diff, line: 2) == "diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -2 +2 @@\n-two\n+TWO\n")
        // A removal is addressed by the line after it, matching its gutter mark.
        #expect(Git.hunkPatch(diff, line: 4)?.hasSuffix("@@ -4 +3,0 @@\n-four\n") == true)
        #expect(Git.hunkPatch(diff, line: 1) == nil)
        #expect(Git.hunkPatch("", line: 1) == nil)
    }

    @Test func stagingAndDiscardingOneHunkLeavesTheOthers() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let file = repo.appendingPathComponent("a.txt")
        try "one\nTWO\nthree\nfive\nsix\n".write(to: file, atomically: true, encoding: .utf8)

        try await Git.applyHunk(file: file, root: repo, line: 2, stage: true, untracked: false)
        #expect(try await Git.run(["diff", "--cached", "--name-only"], in: repo) == "a.txt\n")
        #expect(try await Git.run(["show", ":a.txt"], in: repo) == "one\nTWO\nthree\nfour\nfive\n")

        try await Git.applyHunk(file: file, root: repo, line: 4, stage: false, untracked: false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\nTWO\nthree\nfour\nfive\nsix\n")
        try await Git.applyHunk(file: file, root: repo, line: 6, stage: false, untracked: false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\nTWO\nthree\nfour\nfive\n")

        // Line 2 is now staged only: discarding it must not touch the index or the file.
        await #expect(throws: Git.Failure.self) {
            try await Git.applyHunk(file: file, root: repo, line: 2, stage: false, untracked: false)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\nTWO\nthree\nfour\nfive\n")
    }

    @Test func gitRefusesToRunInsideAHostileEnvironmentWithoutHanging() async throws {
        // A directory that does not exist must fail fast with a short message, not hang or crash.
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-missing-\(UUID().uuidString)")
        await #expect(throws: Git.Failure.self) {
            _ = try await Git.run(["status"], in: missing, timeout: 3)
        }
    }

    @Test @MainActor func modelIgnoresStaleResultsAfterSwitchingFolders() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let model = GitModel()
        model.reset(folder: repo)
        for _ in 0..<100 where model.branchLabel == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.branchLabel == "main")
        // Switching to a non-repository folder must clear every repository-derived value.
        model.reset(folder: FileManager.default.temporaryDirectory.appendingPathComponent("shibui-none-\(UUID().uuidString)"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.branchLabel == nil && model.snapshot == nil && model.marks.isEmpty)
        model.reset(folder: nil)
        #expect(model.unavailable)
    }

    @Test @MainActor func gitInitInAPlainFolderIsPickedUpOnRefresh() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.txt")
        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        let model = GitModel()
        model.reset(folder: folder)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.branchLabel == nil)
        _ = try Git.runBlocking(["init", "-q"], in: folder, allowed: [0], timeout: 10, limit: 100_000)
        model.refresh(documents: [])
        for _ in 0..<100 where model.state(of: file) != .untracked { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.state(of: file) == .untracked)
    }

    @Test @MainActor func aCommitMadeOutsideTheAppRefreshesStatusAndMarks() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let file = repo.appendingPathComponent("a.txt")
        try "one\nCHANGED\nthree\nfour\nfive\n".write(to: file, atomically: true, encoding: .utf8)

        let model = GitModel()
        var changes = 0
        // Mirrors Workspace: every change notification re-reads status and the open file's marks.
        model.onChange = { changes += 1; model.refresh(documents: [(file, 5)]) }
        model.reset(folder: repo)
        for _ in 0..<100 where model.branchLabel == nil { try await Task.sleep(for: .milliseconds(50)) }
        model.refresh(documents: [(file, 5)])
        for _ in 0..<100 where model.marks(for: file).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.state(of: file) == .modified)
        #expect(!model.marks(for: file).isEmpty)
        #expect(changes == 0, "reading git state must not itself look like a change")

        // Commit from "the terminal": no app event fires, only git writes to its own directory.
        _ = try Git.runBlocking(["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                                 "commit", "-q", "-a", "-m", "second"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        for _ in 0..<100 where model.state(of: file) != .clean { try await Task.sleep(for: .milliseconds(50)) }
        #expect(changes >= 1)
        #expect(model.state(of: file) == .clean, "status must follow the commit")
        for _ in 0..<60 where !model.marks(for: file).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.marks(for: file).isEmpty, "gutter marks must clear after the commit")

        // Our own read-only calls must not keep re-triggering the watcher.
        let settled = changes
        try await Task.sleep(for: .milliseconds(1500))
        #expect(changes == settled, "refreshing must not feed back into the watcher (saw \(changes - settled) more)")
    }

    @Test @MainActor func branchSwitchesAndNewFilesAreSeenToo() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let model = GitModel()
        model.onChange = { model.refresh(documents: []) }
        model.reset(folder: repo)
        for _ in 0..<100 where model.branchLabel == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.branchLabel == "main")
        _ = try Git.runBlocking(["checkout", "-q", "-b", "feature/x"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        for _ in 0..<100 where model.branchLabel != "feature/x" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.branchLabel == "feature/x")
        let added = repo.appendingPathComponent("new.txt")
        try "x\n".write(to: added, atomically: true, encoding: .utf8)
        _ = try Git.runBlocking(["add", "new.txt"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        for _ in 0..<100 where model.state(of: added) != .added { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.state(of: added) == .added)
    }

    @Test func watcherResolvesTheRealGitDirectory() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        let directory = try #require(await Git.gitDirectory(for: repo))
        #expect(directory.lastPathComponent == ".git")
        #expect(GitWatcher(gitDirectory: directory, onEvent: {}).watchedCount >= 2)
        #expect(await Git.gitDirectory(for: FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString)")) == nil)
    }

    // MARK: Changes view

    @Test func diffRowsCarryOldAndNewLineNumbers() {
        let diff = """
        diff --git a/a.txt b/a.txt
        index 1..2 100644
        --- a/a.txt
        +++ b/a.txt
        @@ -1,3 +1,3 @@
         one
        -two
        +TWO
         three
        @@ -10,0 +11,1 @@
        +added
        \\ No newline at end of file
        """
        let rows = Git.parseDiff(diff)
        #expect(rows.map(\.kind) == [.hunk, .context, .removed, .added, .context, .hunk, .added, .note])
        #expect(rows[1].old == 1 && rows[1].new == 1)
        #expect(rows[2].old == 2 && rows[2].new == nil && rows[2].text == "two")
        #expect(rows[3].old == nil && rows[3].new == 2 && rows[3].text == "TWO")
        #expect(rows[4].old == 3 && rows[4].new == 3)
        #expect(rows[6].new == 11, "a zero-count old side must not shift the new numbering")
        #expect(rows[7].text == "No newline at end of file")
        #expect(Git.parseDiff("Binary files a/x.png and b/x.png differ").map(\.kind) == [.note])
        #expect(Git.parseDiff("").isEmpty)
    }

    @Test @MainActor func changedFilesAndDiffsCoverModifiedUntrackedAndDeleted() async throws {
        guard let repo = try makeRepository() else { return }
        defer { try? FileManager.default.removeItem(at: repo) }
        try "keep\n".write(to: repo.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        _ = try Git.runBlocking(["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                                 "commit", "-q", "-a", "-m", "x", "--allow-empty"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        _ = try Git.runBlocking(["add", "gone.txt"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        _ = try Git.runBlocking(["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                                 "commit", "-q", "-m", "add gone"], in: repo, allowed: [0], timeout: 10, limit: 100_000)
        try "one\nTWO\nthree\nfour\nfive\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let nested = repo.appendingPathComponent("new/deep")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "fresh\n".write(to: nested.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: repo.appendingPathComponent("gone.txt"))

        let model = GitModel()
        model.reset(folder: repo)
        for _ in 0..<100 where model.changedFiles.count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        let names = model.changedFiles.map { $0.url.lastPathComponent }
        #expect(names == ["a.txt", "gone.txt", "b.txt"], "files only, not the folders that inherit a state (got \(names))")

        let modified = try await model.diff(for: repo.appendingPathComponent("a.txt"))
        #expect(modified.contains { $0.kind == .removed && $0.text == "two" && $0.old == 2 })
        #expect(modified.contains { $0.kind == .added && $0.text == "TWO" && $0.new == 2 })
        let untracked = try await model.diff(for: nested.appendingPathComponent("b.txt"))
        #expect(untracked.filter { $0.kind == .added }.map(\.text) == ["fresh"])
        let deleted = try await model.diff(for: repo.appendingPathComponent("gone.txt"))
        #expect(deleted.filter { $0.kind == .removed }.map(\.text) == ["keep"])
    }
}
