import SwiftUI

/// Only file bytes cross the WebKit bridge; the viewer cannot navigate to the source file.
struct ParquetPreview: View {
    let fileURL: URL
    @State private var encoded: String?
    @State private var message: String?

    var body: some View {
        Group {
            if let message {
                ContentUnavailableView("Cannot preview Parquet", systemImage: "tablecells", description: Text(message))
            } else if let encoded {
                MarkdownPreview(source: encoded, parquet: true) { message = $0 }
            } else { ProgressView("Reading Parquet…") }
        }.task(id: fileURL) {
            encoded = nil
            message = nil
            let url = fileURL
            let result = await Task.detached { Result { try Self.read(url) } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let data): encoded = data
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    nonisolated static func read(_ url: URL) throws -> String {
        let limit = 32 * 1024 * 1024
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= limit else {
            throw ShibuiError.message("Preview supports regular Parquet files up to 32 MiB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, data.starts(with: "PAR1".utf8), data.suffix(4).elementsEqual("PAR1".utf8) else {
            throw ShibuiError.message("Not a supported Parquet file (expected PAR1 header and footer).")
        }
        return data.base64EncodedString()
    }
}
