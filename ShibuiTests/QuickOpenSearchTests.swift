import Foundation
import Testing
@testable import Shibui

private func withTemporaryDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("quick-open-search-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try await body(directory)
}

private func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
}

private func file(_ path: String) -> ProjectNode {
    ProjectNode(id: path, name: (path as NSString).lastPathComponent, url: URL(fileURLWithPath: path), children: nil)
}

@Test func flattenKeepsTreeOrderAndDeduplicates() {
    let nodes = [
        ProjectNode(id: "/w/Sources", name: "Sources", url: nil, children: [
            file("/w/Sources/B.swift"),
            ProjectNode(id: "/w/Sources/Nested", name: "Nested", url: nil, children: [file("/w/Sources/Nested/C.swift")]),
        ]),
        file("/w/A.swift"),
        ProjectNode(id: "group", name: "Group", url: nil, children: [file("/w/Sources/./B.swift"), file("/w/A.swift")]),
    ]
    #expect(WorkspaceFiles.flatten(nodes).map(\.lastPathComponent) == ["B.swift", "C.swift", "A.swift"])
}

@Test func fuzzyScoreRequiresOrderedSubsequence() {
    #expect(FuzzyMatch.score(query: "", path: "a/b.swift") == 0)
    #expect(FuzzyMatch.score(query: "edt", path: "Shibui/Editor.swift") != nil)
    #expect(FuzzyMatch.score(query: "EDITOR", path: "Shibui/Editor.swift") != nil)
    #expect(FuzzyMatch.score(query: "tde", path: "Shibui/Editor.swift") == nil)
    #expect(FuzzyMatch.score(query: "xyz", path: "Shibui/Editor.swift") == nil)
}

@Test func fuzzyScorePrefersFilenamePrefixAndBoundaries() throws {
    let filename = try #require(FuzzyMatch.score(query: "proj", path: "Sources/Project.swift"))
    let directory = try #require(FuzzyMatch.score(query: "proj", path: "project/Main.swift"))
    #expect(filename > directory)

    let prefix = try #require(FuzzyMatch.score(query: "edit", path: "Editor.swift"))
    let middle = try #require(FuzzyMatch.score(query: "edit", path: "Credits.swift"))
    #expect(prefix > middle)

    let camel = try #require(FuzzyMatch.score(query: "fm", path: "FuzzyMatch.swift"))
    let scattered = try #require(FuzzyMatch.score(query: "fm", path: "Informal.swift"))
    #expect(camel > scattered)

    let separator = try #require(FuzzyMatch.score(query: "ws", path: "workspace_search.swift"))
    let plain = try #require(FuzzyMatch.score(query: "ws", path: "towns.swift"))
    #expect(separator > plain)

    let contiguous = try #require(FuzzyMatch.score(query: "ab", path: "xxab.txt"))
    let spread = try #require(FuzzyMatch.score(query: "ab", path: "xaxb.txt"))
    #expect(contiguous > spread)
}

@Test func fuzzyRankUsesRelativePathsAndStableTieBreak() {
    let root = URL(fileURLWithPath: "/w")
    let files = ["/w/b/Main.swift", "/w/a/Main.swift", "/w/Sources/Editor.swift", "/w/Main.swift", "/w/Credits.md"]
        .map { URL(fileURLWithPath: $0) }
    #expect(FuzzyMatch.rank(query: "main", files: files, root: root, limit: 10).map(\.path)
        == ["/w/Main.swift", "/w/a/Main.swift", "/w/b/Main.swift"])
    #expect(FuzzyMatch.rank(query: "edit", files: files, root: root, limit: 1).map(\.path) == ["/w/Sources/Editor.swift"])
    #expect(FuzzyMatch.rank(query: "", files: files, root: root, limit: 2).count == 2)
}

@Test func searchReportsOneBasedPositionsWithCRLF() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appendingPathComponent("a.txt")
        try write("first line\r\n  let émoji = \"😀\" + needle\r\nNEEDLE\r\n", to: url)
        let result = try await WorkspaceSearcher.search("needle", in: [url], options: SearchOptions())
        #expect(result.matches.count == 2)
        let first = try #require(result.matches.first)
        #expect(first.line == 2)
        #expect(first.column == 22)
        #expect(first.preview == "let émoji = \"😀\" + needle")
        #expect(first.matchRange == 19..<25)
        #expect(!first.preview.contains("\r"))
        #expect(result.matches[1].line == 3)
        #expect(result.matches[1].column == 1)
        #expect(result.matches[1].preview == "NEEDLE")
        #expect(first.id == "\(url.path):2:22")
    }
}

@Test func searchHonoursCaseRegexAndWholeWordOptions() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appendingPathComponent("b.swift")
        try write("Value value values\nprice = 3.50 (x)\n", to: url)
        var options = SearchOptions()
        #expect(try await WorkspaceSearcher.search("value", in: [url], options: options).matches.count == 3)
        options.caseSensitive = true
        #expect(try await WorkspaceSearcher.search("value", in: [url], options: options).matches.count == 2)
        options.wholeWord = true
        #expect(try await WorkspaceSearcher.search("value", in: [url], options: options).matches.map(\.column) == [7])
        #expect(try await WorkspaceSearcher.search("3.50 (x)", in: [url], options: SearchOptions()).matches.count == 1)
        #expect(try await WorkspaceSearcher.search("3.5.", in: [url], options: SearchOptions()).matches.isEmpty)
        options = SearchOptions(caseSensitive: false, regex: true, wholeWord: false)
        #expect(try await WorkspaceSearcher.search("val\\w+", in: [url], options: options).matches.count == 3)
        #expect(try await WorkspaceSearcher.search("", in: [url], options: options) == .empty)
        await #expect(throws: ShibuiError.self) {
            try await WorkspaceSearcher.search("(unclosed", in: [url], options: options)
        }
    }
}

@Test func searchSkipsBinaryAndInvalidUTF8AndTruncates() async throws {
    try await withTemporaryDirectory { directory in
        let text = directory.appendingPathComponent("text.txt")
        let binary = directory.appendingPathComponent("binary.bin")
        let invalid = directory.appendingPathComponent("invalid.txt")
        try write(String(repeating: "hit\n", count: 10), to: text)
        try Data("hit".utf8 + [0, 1, 2]).write(to: binary)
        try Data("hit".utf8 + [0xFF, 0xFE]).write(to: invalid)
        let result = try await WorkspaceSearcher.search("hit", in: [binary, invalid, text], options: SearchOptions(), limit: 5)
        #expect(result.skippedFiles == 2)
        #expect(result.matches.count == 5)
        #expect(result.truncated)
        let full = try await WorkspaceSearcher.search("hit", in: [text], options: SearchOptions(), limit: 10)
        #expect(full.matches.count == 10)
        #expect(!full.truncated)
    }
}

@Test func searchPreviewIsLimitedAroundMatch() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appendingPathComponent("long.txt")
        try write(String(repeating: "a", count: 1000) + "target" + String(repeating: "b", count: 1000), to: url)
        let match = try #require(try await WorkspaceSearcher.search("target", in: [url], options: SearchOptions()).matches.first)
        #expect(match.column == 1001)
        #expect(match.preview.utf16.count <= 240)
        let preview = match.preview.utf16
        let lower = preview.index(preview.startIndex, offsetBy: match.matchRange.lowerBound)
        let upper = preview.index(preview.startIndex, offsetBy: match.matchRange.upperBound)
        #expect(String(preview[lower..<upper]) == "target")
    }
}

@Test func searchCancellationThrows() async throws {
    try await withTemporaryDirectory { directory in
        let line = String(repeating: "lorem ipsum dolor sit amet ", count: 40) + "\n"
        let content = String(repeating: line, count: 200)
        let files = try (0..<200).map { index in
            let url = directory.appendingPathComponent("file\(index).txt")
            try write(content, to: url)
            return url
        }
        let task = Task { try await WorkspaceSearcher.search("needle", in: files, options: SearchOptions()) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Test @MainActor func previewAndEditorShareOneBackgroundInEveryTheme() {
    for theme in ThemeStore.shared.themes {
        for dark in [false, true] {
            let palette = theme.palette(dark: dark)
            #expect(palette.preview == palette.editor)
            #expect(palette.web(font: "System Monospaced", size: 14, dark: dark)["background"] as? String == "#" + palette.editor)
        }
    }
    let page = HTMLDocumentPreview.page(source: "<p>x</p>", scriptsAllowed: false, background: "1E1E22")
    #expect(page.contains("background:#1E1E22"))
}

@Test func htmlPreviewInlinesOnlyBoundedLocalCSS() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("site"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try "p{color:red}</style><script>x</script>".write(to: dir.appendingPathComponent("site/a.css"), atomically: true, encoding: .utf8)
    try "secret{}".write(to: dir.appendingPathComponent("outside.css"), atomically: true, encoding: .utf8)
    try String(repeating: "a", count: HTMLPreviewPlugin.maxStylesheetBytes + 1).write(to: dir.appendingPathComponent("site/big.css"), atomically: true, encoding: .utf8)
    let file = dir.appendingPathComponent("site/index.html")
    let html = #"<link rel="stylesheet" href="a.css"><link rel=stylesheet href="../outside.css"><link rel="stylesheet" href="big.css"><link rel="stylesheet" href="https://x/y.css"><link rel="stylesheet" href="/etc/x.css">"#
    guard case .html(let result) = try await HTMLPreviewPlugin().render(PreviewRequest(source: html, fileURL: file)) else { Issue.record("not html"); return }
    #expect(result.contains("<style>p{color:red}<\\/style><script>x<\\/script></style>"))
    #expect(!result.contains("secret"))
    #expect(result.contains("href=\"../outside.css\"") && result.contains("href=\"big.css\"") && result.contains("https://x/y.css"))
    let page = await HTMLDocumentPreview.page(source: result, scriptsAllowed: false)
    #expect(page.contains("style-src 'unsafe-inline'") && page.contains("default-src 'none'") && page.contains("sandbox=\"\""))
    guard case .html(let plain) = try await HTMLPreviewPlugin().render(PreviewRequest(source: html)) else { return }
    #expect(plain == html)
}
