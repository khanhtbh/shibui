import AVKit
import PDFKit
import SQLite3
import SwiftUI

/// Read-only viewers for binary files, all built on system frameworks: PDFKit, AVKit, SQLite.
struct FileViewer: View {
    let url: URL
    let language: SourceLanguage
    var body: some View {
        switch language {
        case .pdf: PDFViewer(url: url)
        case .media: MediaViewer(url: url)
        default: SQLiteViewer(url: url)
        }
    }
}

private struct PDFViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.setAccessibilityLabel(url.lastPathComponent)
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

private struct MediaViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if (view.player?.currentItem?.asset as? AVURLAsset)?.url != url { view.player = AVPlayer(url: url) }
    }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player?.pause() }
}

/// A read-only SQLite connection. Queries run with `query_only`, a row cap and a time limit.
final class SQLiteReader {
    static let rowLimit = 500
    private var db: OpaquePointer?

    init(url: URL) throws {
        // Check the header first: ".db" is used by many non-SQLite formats.
        let header = try FileHandle(forReadingFrom: url).read(upToCount: 16) ?? Data()
        guard header == Data("SQLite format 3\0".utf8) else { throw ShibuiError.message("Not an SQLite 3 database.") }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            defer { sqlite3_close(db) }
            throw ShibuiError.message(String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_exec(db, "PRAGMA query_only = 1", nil, nil, nil)
    }
    deinit { sqlite3_close(db) }

    func tables() throws -> [String] {
        try query("SELECT name FROM sqlite_schema WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name")
            .rows.compactMap { $0.first ?? nil }
    }

    /// First statement only; at most `rowLimit` rows; interrupted after `seconds`.
    func query(_ sql: String, seconds: Double = 5) throws -> TabularData {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ShibuiError.message(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_stmt_readonly(statement) != 0 else { throw ShibuiError.message("Only read-only statements can run here.") }
        let deadline = Unmanaged.passRetained(NSDate(timeIntervalSinceNow: seconds))
        defer { deadline.release() }
        sqlite3_progress_handler(db, 10_000, { context in
            Unmanaged<NSDate>.fromOpaque(context!).takeUnretainedValue().timeIntervalSinceNow < 0 ? 1 : 0
        }, deadline.toOpaque())
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let columns = Int(sqlite3_column_count(statement))
        let header = (0..<columns).map { String(cString: sqlite3_column_name(statement, Int32($0))) }
        var rows: [[String?]] = []
        var truncated = false
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw ShibuiError.message(step == SQLITE_INTERRUPT ? "Query stopped after \(Int(seconds)) s." : String(cString: sqlite3_errmsg(db)))
            }
            if rows.count == Self.rowLimit { truncated = true; break }
            rows.append((0..<Int32(columns)).map { i in
                switch sqlite3_column_type(statement, i) {
                case SQLITE_NULL: nil
                case SQLITE_BLOB: "<blob \(sqlite3_column_bytes(statement, i)) bytes>"
                default: sqlite3_column_text(statement, i).map { String(String(cString: $0).prefix(500)) }
                }
            })
        }
        return TabularData(header: header, rows: rows, totalRows: truncated ? nil : rows.count, truncated: truncated)
    }

    static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
}

private struct SQLiteViewer: View {
    let url: URL
    @State private var reader: SQLiteReader?
    @State private var tables: [String] = []
    @State private var table: String?
    @State private var sql = ""
    @State private var data: TabularData?
    @State private var message: String?

    var body: some View {
        HSplitView {
            List(tables, id: \.self, selection: $table) { Label($0, systemImage: "tablecells") }
                .frame(minWidth: 140, idealWidth: 180, maxWidth: 280)
                .accessibilityLabel("Tables")
            VStack(spacing: 0) {
                HStack {
                    TextField("SELECT … (read-only)", text: $sql).textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced)).onSubmit(run)
                    Button("Run", action: run).keyboardShortcut(.return, modifiers: [.command]).disabled(sql.isEmpty || reader == nil)
                }.padding(8)
                Divider()
                if let message {
                    ContentUnavailableView("Cannot read database", systemImage: "cylinder", description: Text(message))
                } else if let data {
                    TableGrid(data: data)
                } else {
                    Text("Choose a table").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: url) {
            do {
                let reader = try SQLiteReader(url: url)
                self.reader = reader
                tables = try reader.tables()
                table = tables.first
            } catch { message = error.localizedDescription }
        }
        .onChange(of: table) { _, name in
            guard let name else { return }
            sql = "SELECT * FROM \(SQLiteReader.quoted(name))"
            run()
        }
    }

    private func run() {
        guard let reader, !sql.isEmpty else { return }
        do { data = try reader.query(sql); message = nil } catch { message = error.localizedDescription }
    }
}

/// Header + rows grid shared with the CSV preview's look.
struct TableGrid: View {
    let data: TabularData
    var body: some View {
        let columns = max(data.header.count, data.rows.map(\.count).max() ?? 0)
        VStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(data.rows.indices, id: \.self) { r in
                            row(data.rows[r], columns: columns, bold: false)
                                .background(r.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
                        }
                    } header: { row(data.header, columns: columns, bold: true).background(.bar) }
                }.textSelection(.enabled)
            }
            Divider()
            Text(data.truncated ? "First \(data.rows.count) rows, \(data.header.count) columns" : "\(data.rows.count) rows, \(data.header.count) columns")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
        }
    }
    private func row(_ cells: [String?], columns: Int, bold: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<columns, id: \.self) { c in
                let cell = c < cells.count ? cells[c] : ""
                Text(cell ?? "NULL").foregroundStyle(cell == nil ? .secondary : .primary)
                    .font(.system(.body, design: .monospaced).weight(bold ? .semibold : .regular))
                    .lineLimit(3).frame(width: 180, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 3)
            }
        }
    }
}
