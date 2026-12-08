import Foundation

/// Rows/columns shown by TabularPreview. Cells are display strings (nil = null).
struct TabularData: Equatable {
    var header: [String]
    var rows: [[String?]]
    var totalRows: Int?      // nil when unknown (CSV stopped early)
    var truncated: Bool
    var notes: [String] = []
}

enum CSVTable {
    static let maxRows = 10_000

    /// RFC 4180 parser: quoted fields, "" escapes, CR/LF/CRLF (also inside quotes), BOM.
    /// First record is the header. Ragged rows are kept as-is and padded by the UI.
    static func parse(_ text: String, maxRows: Int = maxRows) -> TabularData {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        let delim = sniffDelimiter(bytes)
        var records: [[String?]] = []
        var record: [String?] = []
        var field = [UInt8]()
        var quoted = false, wasQuoted = false, truncated = false
        var i = 0
        let n = bytes.count

        func endField() {
            // ponytail: unquoted empty cells stay "" (not nil); CSV has no null syntax.
            record.append(String(decoding: field, as: UTF8.self)); field.removeAll(keepingCapacity: true); wasQuoted = false
        }
        func endRecord() {
            endField(); records.append(record); record = []
        }
        while i < n {
            let c = bytes[i]
            if quoted {
                if c == 0x22 {
                    if i + 1 < n, bytes[i + 1] == 0x22 { field.append(0x22); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == 0x22, field.isEmpty, !wasQuoted {
                quoted = true; wasQuoted = true
            } else if c == delim {
                endField()
            } else if c == 0x0A || c == 0x0D {
                if c == 0x0D, i + 1 < n, bytes[i + 1] == 0x0A { i += 1 }
                endRecord()
                if records.count > maxRows + 1 { truncated = true; break }
            } else { field.append(c) }
            i += 1
        }
        if !truncated, !(field.isEmpty && record.isEmpty && !wasQuoted) { endRecord() }
        if records.count > maxRows + 1 { truncated = true; records.removeLast() }
        guard let head = records.first else { return TabularData(header: [], rows: [], totalRows: 0, truncated: false) }
        let rows = Array(records.dropFirst())
        return TabularData(header: head.map { $0 ?? "" }, rows: rows, totalRows: truncated ? nil : rows.count, truncated: truncated)
    }

    /// Picks the candidate delimiter that appears most in the first (unquoted) line.
    static func sniffDelimiter(_ b: [UInt8]) -> UInt8 {
        var counts: [UInt8: Int] = [0x2C: 0, 0x3B: 0, 0x09: 0, 0x7C: 0]
        var quoted = false
        for c in b.prefix(64 * 1024) {
            if c == 0x22 { quoted.toggle() }
            else if !quoted, c == 0x0A || c == 0x0D { break }
            else if !quoted, counts[c] != nil { counts[c]! += 1 }
        }
        let best = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }!
        return best.value > 0 ? best.key : 0x2C
    }
}
