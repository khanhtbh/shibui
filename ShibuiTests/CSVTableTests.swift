import Testing
@testable import Shibui

struct CSVTableTests {
    @Test func quotesNewlinesAndEscapes() {
        let t = CSVTable.parse("a,b\r\n\"x,1\",\"line1\nline2\"\r\n\"say \"\"hi\"\"\",\n")
        #expect(t.header == ["a", "b"])
        #expect(t.rows == [["x,1", "line1\nline2"], ["say \"hi\"", ""]])
        #expect(t.totalRows == 2)
    }

    @Test func bomSemicolonNoTrailingNewlineAndEmpty() {
        let t = CSVTable.parse("\u{FEFF}a;b\n1;2")
        #expect(t.header == ["a", "b"])
        #expect(t.rows == [["1", "2"]])
        #expect(CSVTable.parse("a\tb\n1\t2").rows == [["1", "2"]])
        #expect(CSVTable.parse("").header.isEmpty)
    }

    @Test func truncatesAtMaxRows() {
        let t = CSVTable.parse("h\n1\n2\n3\n4\n", maxRows: 2)
        #expect(t.rows.count == 2 && t.truncated && t.totalRows == nil)
    }
}
