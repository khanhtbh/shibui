import AppKit
import Testing
@testable import Shibui

@Test func pinnedHeadersFollowEachLanguagesStructure() throws {
    // Closing lines, sibling sections, and unrelated prose shouldn't inherit stale headers.
    let cases: [(SourceLanguage, String, Int, [Int])] = [
        (.python, "class Outer:\r\n    def f(self): # comment\r\n        return '😀'\r\nafter()", 2, [0, 1]),
        (.python, "if ready:\n    pass\nnext_call()", 2, []),
        (.yaml, "pipeline:\n  stages:\n    - test\nnext: value", 2, [0, 1]),
        (.markdown, "# Root\n## Child\n```sh\n# Not a heading\n```\nbody\n# Other\nend", 5, [0, 1]),
        (.markdown, "# Root\n## Child\nbody\n## Next\nend", 4, [0, 3]),
        (.html, "<SECTION data-note=\"<not-real>\">\n<br>\n<article>\ntext\n</article>\n</section>", 3, [0, 2]),
        (.svg, "<svg>\n<g\n id=\"x\">\n<path/>\ntext\n</g>\n</svg>", 4, [0, 1]),
        (.shell, "if test -d .; then\n  for x in a b; do\n    echo \"done\"\n  done\nfi", 2, [0, 1]),
        (.sql, "SELECT 'not;done',\n  value\nFROM data;\nUPDATE t\nSET v=2;", 2, [0]),
        (.sql, "SELECT 'not;done',\n  value\nFROM data;\nUPDATE t\nSET v=2;", 4, [3]),
        (.json, "{\n  \"a\": [\n    0\n  ]\n}", 2, [0, 1]),
        (.plain, "Notes:\n  nested:\n    item\nUnrelated", 2, [0, 1]),
        (.plain, "This is prose.\nNo structure here.\nNor here.", 2, [])
    ]
    for (language, source, line, expected) in cases {
        let tokens = try SyntaxHighlighter.tokens(in: source, language: language)
        let outline = CodeOutline(source: source, tokens: tokens, language: language)
        #expect(outline.pinnedLines(before: line) == expected, "Incorrect \(language.rawValue) header stack at \(line)")
    }
    for language: SourceLanguage in [.swift, .kotlin, .dart, .java, .javascript, .typescript, .c, .cpp, .csharp, .rust, .css, .powershell] {
        let source = "outer {\n inner {\n   value\n }\n}"
        let outline = CodeOutline(source: source, tokens: try SyntaxHighlighter.tokens(in: source, language: language), language: language)
        #expect(outline.pinnedLines(before: 2) == [0, 1])
    }
}

@Test func minimapDrawingAndHitTestingUseTheSamePadding() {
    let map = CodeMapLayout(bounds: CGRect(x: 0, y: 0, width: 76, height: 120), lines: 100)
    #expect(map.content.minY > 0 && map.content.minX > 0)
    #expect(map.line(at: map.y(for: 42) + map.step / 2) == 42)
    #expect(map.line(at: 0) == 0)
    #expect(map.line(at: 120) == 99)
}

@MainActor private final class MultiEditWindow: NSWindow {
    let manager = UndoManager()
    override var undoManager: UndoManager? { manager }
}

@Test @MainActor func multiCursorTypingDeletionAndUndo() {
    let window = MultiEditWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    let view = SwiftEditor.CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    window.contentView = view
    view.allowsUndo = true
    view.string = "one\ntwo"
    view.selectedRanges = [NSValue(range: NSRange(location: 0, length: 0)), NSValue(range: NSRange(location: 4, length: 0))]
    view.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "Xone\nXtwo")
    window.manager.undo()
    #expect(view.string == "one\ntwo")
    window.manager.redo()
    #expect(view.string == "Xone\nXtwo")
    view.deleteBackward(nil)
    #expect(view.string == "one\ntwo")
}

@Test @MainActor func nextOccurrenceAndRevealClamp() {
    let view = SwiftEditor.CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    view.string = "name name\nx"
    view.setSelectedRange(NSRange(location: 1, length: 0))
    view.addNextOccurrence(nil)
    #expect(view.selectedRange() == NSRange(location: 0, length: 4))
    view.addNextOccurrence(nil)
    #expect(view.selectedRanges.count == 2)
    view.insertText("id", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "id id\nx")
    view.reveal(line: 100, column: 100)
    #expect(view.selectedRange() == NSRange(location: 7, length: 0))
    view.reveal(line: 1, column: 4)
    view.addCaretBelow(nil)
    #expect(view.selectedRanges.map(\.rangeValue).contains(NSRange(location: 7, length: 0)))
}

@Test @MainActor func multiCursorNewlinesAndForwardDeletion() {
    let view = SwiftEditor.CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    view.string = "  a\n  b"
    view.selectedRanges = [NSValue(range: NSRange(location: 3, length: 0)), NSValue(range: NSRange(location: 7, length: 0))]
    view.insertNewline(nil)
    #expect(view.string == "  a\n  \n  b\n  ")
    view.string = "😀a\n😀b"
    view.selectedRanges = [NSValue(range: NSRange(location: 0, length: 0)), NSValue(range: NSRange(location: 4, length: 0))]
    view.deleteForward(nil)
    #expect(view.string == "a\nb")
}

@Test @MainActor func inputMethodCollapsesMultipleCarets() {
    let view = SwiftEditor.CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    view.string = "one two"
    view.selectedRanges = [NSValue(range: NSRange(location: 0, length: 0)), NSValue(range: NSRange(location: 4, length: 0))]
    view.setMarkedText("a", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.selectedRanges.count == 1)
    #expect(view.string == "aone two")
    view.unmarkText()
}
