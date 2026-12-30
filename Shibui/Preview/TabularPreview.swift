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
        Group {
            if data.header.isEmpty {
                Text("Empty file").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { TableGrid(data: data) }
        }
        .task(id: source) {
            let text = source
            let result = await Task.detached { CSVTable.parse(text) }.value
            if !Task.isCancelled { data = result }
        }
    }
}
