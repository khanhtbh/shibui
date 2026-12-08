import Foundation
import Testing
@testable import Shibui

@Suite(.serialized)
struct RecentItemsTests {
    /// An isolated defaults suite plus a temp folder holding real files, so pruning is exercised.
    private struct Fixture {
        let suite = "ShibuiTests.Recents." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shibui-recents-" + UUID().uuidString).resolvingSymlinksInPath()
        var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
        func items(limit: Int = 10) -> RecentItems { RecentItems(defaults: defaults, limit: limit) }

        init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

        func file(_ name: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func newestFirstAndRepeatedEntriesMoveToTheFront() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items()
        let a = try fixture.file("a.swift"), b = try fixture.file("b.swift"), c = try fixture.file("c.swift")
        for url in [a, b, c] { items.note(url, .file) }
        #expect(items.urls(.file).map(\.lastPathComponent) == ["c.swift", "b.swift", "a.swift"])
        items.note(a, .file)
        #expect(items.urls(.file).map(\.lastPathComponent) == ["a.swift", "c.swift", "b.swift"])
    }

    @Test func aSymlinkAndItsTargetAreOneEntry() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items()
        let target = try fixture.file("target.txt")
        let link = fixture.directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        items.note(target, .file)
        items.note(link, .file)
        #expect(items.urls(.file).count == 1)
    }

    @Test func listIsCappedAndDropsTheOldest() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items(limit: 10)
        let urls = try (1...12).map { try fixture.file("f\($0).txt") }
        urls.forEach { items.note($0, .file) }
        let names = items.urls(.file).map(\.lastPathComponent)
        #expect(names.count == 10)
        #expect(names.first == "f12.txt" && names.last == "f3.txt")
    }

    @Test func missingPathsArePrunedAndTheStoredListShrinks() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items()
        let keep = try fixture.file("keep.txt"), gone = try fixture.file("gone.txt")
        items.note(keep, .file); items.note(gone, .file)
        try FileManager.default.removeItem(at: gone)
        #expect(items.urls(.file).map(\.lastPathComponent) == ["keep.txt"])
        #expect(fixture.defaults.stringArray(forKey: RecentItems.Kind.file.rawValue)?.count == 1)
    }

    @Test func filesAndFoldersAreIndependentAndClearOnlyTouchesOneKind() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items()
        items.note(try fixture.file("a.txt"), .file)
        items.note(fixture.directory, .folder)
        items.clear(.file)
        #expect(items.urls(.file).isEmpty)
        #expect(items.urls(.folder).count == 1)
    }

    @Test func aNonexistentPathIsNeverRecorded() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let items = fixture.items()
        items.note(fixture.directory.appendingPathComponent("nope.txt"), .file)
        #expect(items.urls(.file).isEmpty)
    }

    @Test func listsPersistAcrossInstances() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        fixture.items().note(fixture.directory, .folder)
        #expect(fixture.items().urls(.folder).map(\.path) == [fixture.directory.path])
    }

    @Test @MainActor func observableStoreReflectsChanges() throws {
        let fixture = try Fixture(); defer { fixture.cleanUp() }
        let store = RecentStore(items: fixture.items())
        #expect(store.files.isEmpty && store.folders.isEmpty)
        store.note(try fixture.file("x.txt"), .file)
        store.note(fixture.directory, .folder)
        #expect(store.files.count == 1 && store.folders.count == 1)
        store.clear(.folder)
        #expect(store.folders.isEmpty && store.files.count == 1)
    }
}

@Suite(.serialized)
@MainActor
struct WorkspaceRegistryTests {
    @Test func registryHoldsWorkspacesWeaklyAndForgetsClosedOnes() {
        let registry = WorkspaceRegistry()
        var first: Workspace? = Workspace()
        let second = Workspace()
        registry.add(first!); registry.add(second); registry.add(second)
        #expect(registry.all.count == 2, "adding the same workspace twice must not duplicate it")
        first = nil
        #expect(registry.all.count == 1 && registry.all.first === second)
        #expect(registry.remove(second) && registry.all.isEmpty)
        #expect(!registry.remove(second))
    }

    @Test func aFileOrFolderOpenInAnotherWindowIsFoundNotDuplicated() throws {
        let registry = WorkspaceRegistry()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-reg-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.swift")
        try "let a = 1\n".write(to: file, atomically: true, encoding: .utf8)

        let one = Workspace(), two = Workspace()
        registry.add(one); registry.add(two)
        one.folderURL = folder
        let document = EditorDocument(text: "let a = 1\n", fileURL: file)
        one.documents.append(document)

        #expect(registry.workspace(openingFolder: folder, excluding: two) === one)
        #expect(registry.workspace(openingFolder: folder, excluding: one) == nil, "a window never conflicts with itself")
        let holder = registry.holder(of: file, excluding: two)
        #expect(holder?.workspace === one && holder?.document === document)
        #expect(registry.holder(of: file, excluding: one) == nil)
    }

    @Test func workspacesAreIndependentPerWindow() {
        let one = Workspace(), two = Workspace()
        one.newDocument()
        #expect(one.documents.count == 1 && two.documents.isEmpty)
        #expect(one.terminals !== two.terminals && one.git !== two.git)
    }

    @Test func recentsAreOnlyWrittenForRealWindows() throws {
        let workspace = Workspace()
        #expect(!workspace.recordsRecents, "test and preview workspaces must not touch the user's recents")
    }
}

@Test func settingsMigrateOnceFromTheFormerName() throws {
    let oldName = "ShibuiTests.Old." + UUID().uuidString, newName = "ShibuiTests.New." + UUID().uuidString
    let old = try #require(UserDefaults(suiteName: oldName)), new = try #require(UserDefaults(suiteName: newName))
    defer { old.removePersistentDomain(forName: oldName); new.removePersistentDomain(forName: newName) }
    old.set("Gruvbox", forKey: "editor.theme")
    old.set(["/tmp/a"], forKey: "recent.folders")
    old.set(16.0, forKey: "editor.size")
    old.set("x", forKey: "NSWindow Frame main")
    new.set(12.0, forKey: "editor.size") // already chosen in the new app: kept
    SettingsMigration.run(into: new, from: old)
    #expect(new.string(forKey: "editor.theme") == "Gruvbox")
    #expect(new.stringArray(forKey: "recent.folders") == ["/tmp/a"])
    #expect(new.double(forKey: "editor.size") == 12)
    #expect(new.object(forKey: "NSWindow Frame main") == nil)
    old.set("Nord", forKey: "editor.theme")
    new.removeObject(forKey: "editor.theme")
    SettingsMigration.run(into: new, from: old) // second launch: no copy
    #expect(new.object(forKey: "editor.theme") == nil)
    #expect(old.string(forKey: "editor.theme") == "Nord", "the old domain is never changed")
}
