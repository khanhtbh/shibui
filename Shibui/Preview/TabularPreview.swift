import SwiftUI

/// CSV/TSV table preview. Parquet is delegated to `ParquetPreview(fileURL:)`.
struct TabularPreview: View {
    let source: String
    let fileURL: URL
    let isParquet: Bool

    var body: some View {
        if isParquet { ParquetPreview(fileURL: fileURL) } else { CSVPreview(source: source) }
    }
}

private struct CSVPreview: View {
    let source: String
    @State private var data = TabularData(header: [], rows: [], totalRows: 0, truncated: false)

    var body: some View {
        VStack(spacing: 0) {
            if data.header.isEmpty {
                Text("Empty file").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let columns = max(data.header.count, data.rows.map(\.count).max() ?? 0)
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        Section {
                            ForEach(data.rows.indices, id: \.self) { r in
                                row(data.rows[r].map { $0 ?? "" }, columns: columns, bold: false)
                                    .background(r.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
                            }
                        } header: {
                            row(data.header, columns: columns, bold: true).background(.bar)
                        }
                    }
                    .textSelection(.enabled)
                }
                Divider()
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
            }
        }
        .task(id: source) {
            let text = source
            let result = await Task.detached { CSVTable.parse(text) }.value
            if !Task.isCancelled { data = result }
        }
    }

    private var status: String {
        let cols = "\(data.header.count) columns"
        return data.truncated ? "First \(data.rows.count) rows shown, \(cols)" : "\(data.rows.count) rows, \(cols)"
    }

    private func row(_ cells: [String], columns: Int, bold: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<columns, id: \.self) { c in
                Text(c < cells.count ? String(cells[c].prefix(500)) : "")
                    .font(.system(.body, design: .monospaced).weight(bold ? .semibold : .regular))
                    .lineLimit(3)
                    .frame(width: 180, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 3)
            }
        }
    }
}
