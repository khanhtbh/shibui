import Foundation
import UniformTypeIdentifiers

protocol LanguagePlugin: Sendable {
    var id: SourceLanguage { get }
    var extensions: Set<String> { get }
    var lineComment: String? { get }
    func tokens(in source: String) throws -> [SyntaxToken]
}

struct BuiltinLanguagePlugin: LanguagePlugin {
    let id: SourceLanguage
    let extensions: Set<String>
    var lineComment: String? { id.builtinCommentPrefix }
    func tokens(in source: String) throws -> [SyntaxToken] {
        try SyntaxHighlighter.builtinTokens(in: source, language: id)
    }
}

struct PreviewRequest: Sendable {
    let source: String
    var fileURL: URL? = nil
}

enum PreviewOutput: Sendable {
    case markdown(String)
    case html(String)
    case mermaid(String)
    case drawio(String)
    case table(source: String, url: URL, parquet: Bool)
    case file(url: URL, language: SourceLanguage)
}

/// Document viewers only: previews render source without compiling or executing project code.
protocol PreviewPlugin: Sendable {
    var id: String { get }
    var languages: Set<SourceLanguage> { get }
    var summary: String { get }
    func render(_ request: PreviewRequest) async throws -> PreviewOutput
}

struct FilePreviewPlugin: PreviewPlugin {
    let language: SourceLanguage
    var id: String { "builtin." + language.rawValue }
    var languages: Set<SourceLanguage> { [language] }
    let summary: String

    func render(_ request: PreviewRequest) async throws -> PreviewOutput {
        try Task.checkCancellation()
        switch language {
        case .mermaid: return .mermaid(request.source)
        case .drawio:
            guard !request.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShibuiError.message("The diagram is empty.") }
            guard request.source.utf8.count <= 10_000_000 else { throw ShibuiError.message("The diagram is too large to preview.") }
            return .drawio(request.source)
        case .csv, .parquet:
            guard let url = request.fileURL else { throw ShibuiError.message("Table preview needs a file.") }
            return .table(source: request.source, url: url, parquet: language == .parquet)
        case .pdf, .media, .sqlite:
            guard let url = request.fileURL else { throw ShibuiError.message("This viewer needs a file.") }
            return .file(url: url, language: language)
        default: throw ShibuiError.message("Unsupported preview format.")
        }
    }
}

struct MarkdownPreviewPlugin: PreviewPlugin {
    let id = "builtin.markdown"
    let languages: Set<SourceLanguage> = [.markdown]
    let summary = "Markdown + Mermaid · Offline rendering; scripts, remote images and links are disabled."
    func render(_ request: PreviewRequest) async throws -> PreviewOutput {
        try Task.checkCancellation()
        return .markdown(Self.inlineImages(request.source, file: request.fileURL))
    }

    /// Local images under the document's folder become data URIs; the renderer only accepts data: images.
    /// ponytail: `![alt](path)` only — no titles, `<img src>` or reference-style links; add when needed.
    static func inlineImages(_ source: String, file: URL?) -> String {
        guard let file, let regex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(<?([^)\s>]+)>?\)"#) else { return source }
        let root = file.deletingLastPathComponent().standardizedFileURL
        let text = source as NSString
        var result = ""
        var end = 0
        for match in regex.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            result += text.substring(with: NSRange(location: end, length: match.range.location - end))
            let raw = text.substring(with: match.range(at: 2))
            let path = raw.removingPercentEncoding ?? raw
            let url = root.appendingPathComponent(path).standardizedFileURL
            if !path.hasPrefix("/"), !path.contains(":"), url.path.hasPrefix(root.path + "/"),
               let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image), let mime = type.preferredMIMEType,
               let data = try? Data(contentsOf: url), data.count <= 20_000_000 {
                result += "![" + text.substring(with: match.range(at: 1)) + "](data:" + mime + ";base64," + data.base64EncodedString() + ")"
            } else {
                result += text.substring(with: match.range)
            }
            end = match.range.location + match.range.length
        }
        return result + text.substring(from: end)
    }
}

struct HTMLPreviewPlugin: PreviewPlugin {
        let id = "builtin.html"
        let languages: Set<SourceLanguage> = [.html, .svg]
            let summary = "HTML / SVG · Scripts require explicit consent. Network and local-file access are blocked."
        func render(_ request: PreviewRequest) async throws -> PreviewOutput {
            try Task.checkCancellation()
            guard let file = request.fileURL else { return .html(request.source) }
            return .html(Self.inlineLocalCSS(request.source, relativeTo: file))
        }

        static let maxStylesheetBytes = 512 * 1024, maxTotalBytes = 1024 * 1024, maxStylesheets = 8

        /// Replaces `<link rel=stylesheet href=local.css>` with inline `<style>`, so the CSP (no file/network access) stays intact.
        /// Only regular .css files inside the document's directory are read; other links are left untouched and stay blocked.
        static func inlineLocalCSS(_ source: String, relativeTo file: URL) -> String {
            guard let tags = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: .caseInsensitive),
                  let rel = try? NSRegularExpression(pattern: "\\brel\\s*=\\s*[\"']?stylesheet\\b", options: .caseInsensitive),
                  let href = try? NSRegularExpression(pattern: "\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", options: .caseInsensitive) else { return source }
            let root = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            let ns = source as NSString
            var out = "", cursor = 0, total = 0, count = 0
            for m in tags.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let tag = ns.substring(with: m.range) as NSString, r = NSRange(location: 0, length: tag.length)
                guard count < maxStylesheets, rel.firstMatch(in: tag as String, range: r) != nil,
                      let h = href.firstMatch(in: tag as String, range: r),
                      let g = [1, 2].map({ h.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                      let css = readStylesheet(tag.substring(with: g), root: root, budget: maxTotalBytes - total) else { continue }
                total += css.utf8.count; count += 1
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                out += "<style>" + css.replacingOccurrences(of: "</", with: "<\\/") + "</style>"
                cursor = m.range.location + m.range.length
            }
            return out + ns.substring(from: cursor)
        }

        private static func readStylesheet(_ href: String, root: String, budget: Int) -> String? {
            guard !href.isEmpty, !href.hasPrefix("/"), !href.contains(":"), !href.contains("?"), !href.contains("#"),
                  let decoded = href.removingPercentEncoding, !decoded.contains("\0"),
                  decoded.lowercased().hasSuffix(".css") else { return nil }
            let url = URL(fileURLWithPath: root).appendingPathComponent(decoded).resolvingSymlinksInPath().standardizedFileURL
            guard url.path.hasPrefix(root + "/"),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let limit = min(maxStylesheetBytes, budget)
            guard limit > 0, let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    struct PluginRegistry: Sendable {
    let languages: [any LanguagePlugin]
    let previews: [any PreviewPlugin]

    init(languages: [any LanguagePlugin], previews: [any PreviewPlugin]) throws {
        guard Set(languages.map(\.id)).count == languages.count,
              Set(previews.map(\.id)).count == previews.count else { throw ShibuiError.message("Duplicate plugin identifier.") }
        let extensions = languages.flatMap { $0.extensions }
        guard Set(extensions).count == extensions.count else { throw ShibuiError.message("Language plugins have conflicting extensions.") }
        let previewLanguages = previews.flatMap { $0.languages }
        guard Set(previewLanguages).count == previewLanguages.count,
              Set(previewLanguages).isSubset(of: Set(languages.map(\.id))) else { throw ShibuiError.message("Preview plugins conflict or reference an unregistered language.") }
        self.languages = languages
        self.previews = previews
    }

    func detect(_ url: URL?) -> SourceLanguage {
        guard let url else { return .swift }
        return languages.first { $0.extensions.contains(url.pathExtension.lowercased()) }?.id ?? .plain
    }
    func language(_ id: SourceLanguage) -> (any LanguagePlugin)? { languages.first { $0.id == id } }
    func preview(_ language: SourceLanguage) -> (any PreviewPlugin)? { previews.first { $0.languages.contains(language) } }

    static let builtin: PluginRegistry = {
        let definitions: [(SourceLanguage, String)] = [
            (.swift, "swift"), (.kotlin, "kt kts"), (.dart, "dart"), (.java, "java"),
            (.javascript, "js jsx mjs cjs"), (.typescript, "ts tsx"), (.python, "py pyw"),
            (.c, "c h"), (.cpp, "cpp cc cxx hpp hxx"), (.csharp, "cs"), (.rust, "rs"),
            (.mermaid, "mmd mermaid"), (.drawio, "drawio"), (.csv, "csv"), (.parquet, "parquet"),
            (.pdf, "pdf"), (.media, "mp4 mov m4v mp3 m4a wav aiff aif"), (.sqlite, "sqlite sqlite3 db"),
            (.markdown, "md markdown"), (.json, "json jsonc"), (.yaml, "yaml yml"),
            (.html, "html htm xml"), (.svg, "svg"), (.css, "css scss"), (.sql, "sql"),
            (.shell, "sh bash zsh"), (.powershell, "ps1 psm1"), (.plain, "txt")
        ]
        do {
            return try PluginRegistry(languages: definitions.map { BuiltinLanguagePlugin(id: $0.0, extensions: Set($0.1.split(separator: " ").map(String.init))) },
                                      previews: [MarkdownPreviewPlugin(), HTMLPreviewPlugin(),
                                                 FilePreviewPlugin(language: .mermaid, summary: "Mermaid diagram"),
                                                 FilePreviewPlugin(language: .drawio, summary: "draw.io diagram"),
                                                 FilePreviewPlugin(language: .csv, summary: "CSV table"),
                                                 FilePreviewPlugin(language: .parquet, summary: "Parquet table"),
                                                 FilePreviewPlugin(language: .pdf, summary: "PDF document"),
                                                 FilePreviewPlugin(language: .media, summary: "Audio / video"),
                                                 FilePreviewPlugin(language: .sqlite, summary: "SQLite database · read-only")])
        } catch { preconditionFailure("Invalid built-in plugin registration: \(error)") }
    }()
}
