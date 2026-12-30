import AppKit
import SwiftUI

struct SourceLanguage: RawRepresentable, Hashable, Sendable, CaseIterable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    static let swift = Self(rawValue: "swift"), kotlin = Self(rawValue: "kotlin"), dart = Self(rawValue: "dart")
    static let java = Self(rawValue: "java"), javascript = Self(rawValue: "javascript"), typescript = Self(rawValue: "typescript")
    static let python = Self(rawValue: "python"), c = Self(rawValue: "c"), cpp = Self(rawValue: "cpp")
    static let csharp = Self(rawValue: "csharp"), rust = Self(rawValue: "rust"), markdown = Self(rawValue: "markdown")
    static let json = Self(rawValue: "json"), yaml = Self(rawValue: "yaml"), html = Self(rawValue: "html")
    static let css = Self(rawValue: "css"), sql = Self(rawValue: "sql"), shell = Self(rawValue: "shell")
    static let powershell = Self(rawValue: "powershell"), plain = Self(rawValue: "plain")
    static let mermaid = Self(rawValue: "mermaid"), drawio = Self(rawValue: "drawio")
    static let csv = Self(rawValue: "csv"), parquet = Self(rawValue: "parquet")
    static let svg = Self(rawValue: "svg")
    static let pdf = Self(rawValue: "pdf"), media = Self(rawValue: "media"), sqlite = Self(rawValue: "sqlite")
    /// Binary files that open straight into a read-only viewer, never as text.
    var isBinaryViewer: Bool { [.parquet, .pdf, .media, .sqlite].contains(self) }
    static var allCases: [Self] { PluginRegistry.builtin.languages.map(\.id) }

    static func detect(_ url: URL?) -> SourceLanguage {
        PluginRegistry.builtin.detect(url)
    }

    var commentPrefix: String? {
        PluginRegistry.builtin.language(self)?.lineComment
    }

    var builtinCommentPrefix: String? {
        switch self {
        case .python, .yaml, .shell, .powershell: "#"
        case .sql: "--"
        case .mermaid: "%%"
        case .html, .svg, .css, .json, .markdown, .plain, .drawio, .csv, .parquet, .pdf, .media, .sqlite: nil
        default: "//"
        }
    }

    var previewDescription: String {
        if let preview = PluginRegistry.builtin.preview(self) { return preview.summary }
        return "No preview for \(rawValue) files."
    }
}

struct SyntaxToken: Sendable {
    enum Kind: Sendable { case comment, string, attribute, keyword, number, type, call }
    let range: NSRange
    let kind: Kind
}

enum SyntaxHighlighter {
    static func tokens(in source: String, language: SourceLanguage) throws -> [SyntaxToken] {
        guard let plugin = PluginRegistry.builtin.language(language) else { throw ShibuiError.message("No registered highlighter for \(language.rawValue).") }
        return try plugin.tokens(in: source)
    }

    static func builtinTokens(in source: String, language: SourceLanguage) throws -> [SyntaxToken] {
        guard ![.plain, .csv, .mermaid, .drawio, .parquet, .pdf, .media, .sqlite].contains(language) else { return [] }
        let words: String
        switch language {
        case .swift:
            words = "import struct class enum protocol extension func var let return if else switch case for in some any private fileprivate public internal open static override init deinit self Self true false nil async await throws throw try guard defer do catch where while repeat break continue actor nonisolated isolated mutating weak unowned as is typealias associatedtype"
        case .python: words = "import from as def class return if elif else for in while with try except finally raise pass break continue lambda yield async await True False None and or not is global nonlocal"
        case .rust: words = "use mod pub struct enum impl trait fn let mut const static self Self return if else match loop while for in move async await unsafe dyn ref where crate super true false"
        case .kotlin: words = "package import class interface object fun val var return if else when for in while do try catch finally throw suspend override private public internal data sealed companion true false null is as"
        case .dart: words = "import export library part class mixin extension enum abstract final const var dynamic void return if else switch case for in while do try catch finally throw async await yield new static true false null required late super this"
        case .javascript, .typescript: words = "import export from class interface type extends implements function const let var return if else switch case for of in while do try catch finally throw async await new static public private protected true false null undefined this typeof instanceof default"
        case .sql: words = "SELECT FROM WHERE JOIN INNER LEFT RIGHT ON GROUP BY ORDER HAVING LIMIT INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX DROP ALTER NULL NOT AND OR AS DISTINCT ASC DESC WITH UNION ALL"
        case .shell: words = "if then else elif fi for in do done while case esac function export local return true false"
        case .powershell: words = "function param if else elseif switch foreach in while do until try catch finally throw return begin process end class filter"
        case .json: words = "true false null"
        case .yaml: words = "true false null yes no on off"
        default: words = "package import using namespace class struct enum interface public private protected static final const let var auto void int float double char bool boolean string String return if else switch case for in while do try catch finally throw throws new this super true false null nullptr virtual override template typedef sizeof async await get set"
        }
        let comment: String
        switch language {
        case .python, .yaml, .shell: comment = #"#[^\n]*"#
        case .powershell: comment = #"<#[\s\S]*?#>|#[^\n]*"#
        case .sql: comment = #"--[^\n]*|/\*[\s\S]*?(?:\*/|$)"#
        case .html, .svg, .markdown: comment = #"<!--[\s\S]*?(?:-->|$)"#
        case .css: comment = #"/\*[\s\S]*?(?:\*/|$)"#
        case .json: comment = #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#
        default: comment = #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#
        }
        let singleQuote = language == .rust
            ? #"'(?:\\(?:u\{[0-9a-fA-F]+\}|x[0-9a-fA-F]{2}|.)|[^'\\\n])'"#
            : #"'(?:\\.|[^'\\\n])*(?:'|$)"#
        let string = #"\"\"\"[\s\S]*?(?:\"\"\"|$)|'''[\s\S]*?(?:'''|$)|\"(?:\\.|[^\"\\\n])*(?:\"|$)|`(?:\\.|[^`\\])*(?:`|$)|"# + singleQuote
        let attribute = language == .markdown ? #"^#{1,6}[^\n]*|\*\*[^\n]*?\*\*"# : #"@[A-Za-z_][A-Za-z_0-9]*"#
        let number = #"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|[0-9][0-9_]*(?:\.[0-9_]+)?(?:[eE][+-]?[0-9_]+)?)\b"#
        let type = (language == .html || language == .svg) ? #"(?<=<)/?[A-Za-z][A-Za-z0-9:-]*"# : #"\b[A-Z][A-Za-z_0-9]*\b"#
        let alternatives = [comment, string, attribute, "\\b(?:" + words.components(separatedBy: " ").joined(separator: "|") + ")\\b", number, type, #"\b[a-z_][A-Za-z_0-9]*(?=\s*\()"#]
        let pattern = alternatives.map { "(" + $0 + ")" }.joined(separator: "|")
        let options: NSRegularExpression.Options = language == .sql ? [.anchorsMatchLines, .caseInsensitive] : [.anchorsMatchLines]
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        let kinds: [SyntaxToken.Kind] = [.comment, .string, .attribute, .keyword, .number, .type, .call]
        let protected = language == .swift ? swiftLiterals(in: source) : []
        let masked = NSMutableString(string: source)
        for token in protected.reversed() {
            masked.replaceCharacters(in: token.range, with: String(repeating: " ", count: token.range.length))
        }
        let tokens: [SyntaxToken] = regex.matches(in: masked as String, range: NSRange(location: 0, length: masked.length)).compactMap { match in
            for group in 1..<match.numberOfRanges where match.range(at: group).location != NSNotFound {
                return SyntaxToken(range: match.range, kind: kinds[group - 1])
            }
            return nil
        }
        return (tokens + protected).sorted { $0.range.location < $1.range.location }
    }

    private static func swiftLiterals(in source: String) -> [SyntaxToken] {
        let text = Array(source.utf16)
        var index = 0
        var tokens: [SyntaxToken] = []
        func matches(_ pattern: [UInt16], at offset: Int) -> Bool {
            offset + pattern.count <= text.count && text[offset..<(offset + pattern.count)].elementsEqual(pattern)
        }
        while index < text.count {
            let start = index
            if matches([47, 47], at: index) {
                index += 2
                while index < text.count && text[index] != 10 && text[index] != 13 { index += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: index - start), kind: .comment))
            } else if matches([47, 42], at: index) {
                index += 2
                var depth = 1
                while index < text.count && depth > 0 {
                    if matches([47, 42], at: index) { depth += 1; index += 2 }
                    else if matches([42, 47], at: index) { depth -= 1; index += 2 }
                    else { index += 1 }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: index - start), kind: .comment))
            } else {
                var quote = index
                while quote < text.count && text[quote] == 35 { quote += 1 }
                guard quote < text.count && text[quote] == 34 else { index += 1; continue }
                let hashes = quote - index
                let triple = matches([34, 34, 34], at: quote)
                let close = Array(repeating: UInt16(34), count: triple ? 3 : 1) + Array(repeating: UInt16(35), count: hashes)
                index = quote + (triple ? 3 : 1)
                while index < text.count {
                    if matches(close, at: index) { index += close.count; break }
                    if !triple && (text[index] == 10 || text[index] == 13) { break }
                    if matches([92] + Array(repeating: UInt16(35), count: hashes), at: index) {
                        index = min(text.count, index + hashes + 2)
                    } else { index += 1 }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: index - start), kind: .string))
            }
        }
        return tokens
    }
}
