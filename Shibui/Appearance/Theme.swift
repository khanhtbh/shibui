import AppKit
import Observation

/// A color theme loaded from JSON: the bundled `Themes` folder, then the user's
/// Application Support `Themes` folder (same name replaces the bundled theme).
/// Colors are resolved once at load, since `color(for:)` runs per syntax token.
struct EditorTheme: Equatable, Sendable {
    struct Variant: Equatable, Sendable {
        let palette: ThemePalette
        let syntax: [SyntaxToken.Kind: NSColor]
        /// 16 ANSI colors as 6 uppercase hex digits: black, red, green, yellow, blue, magenta, cyan, white, then the bright eight.
        let ansi: [String]
    }
    let name: String
    let light: Variant
    let dark: Variant

    func palette(dark: Bool) -> ThemePalette { (dark ? self.dark : light).palette }
    func color(for token: SyntaxToken.Kind, dark: Bool = false) -> NSColor { (dark ? self.dark : light).syntax[token] ?? .textColor }
    func ansi(dark: Bool) -> [String] { (dark ? self.dark : light).ansi }

    struct Invalid: Error { let reason: String }

    private struct File: Decodable { let name: String; let light: VariantFile?; let dark: VariantFile? }
    private struct VariantFile: Decodable {
        let editor, text, accent, surface: String
        let syntax: [String: String]
        let ansi: [String]
    }

    private static let roles: [String: SyntaxToken.Kind] = [
        "keyword": .keyword, "string": .string, "number": .number, "type": .type,
        "attribute": .attribute, "call": .call, "comment": .comment
    ]
    /// The only non-hex syntax values accepted. Untrusted names are never resolved by selector or KVC.
    private static let systemColors: [String: NSColor] = [
        "systemRed": .systemRed, "systemOrange": .systemOrange, "systemYellow": .systemYellow,
        "systemGreen": .systemGreen, "systemMint": .systemMint, "systemTeal": .systemTeal,
        "systemCyan": .systemCyan, "systemBlue": .systemBlue, "systemIndigo": .systemIndigo,
        "systemPurple": .systemPurple, "systemPink": .systemPink, "systemBrown": .systemBrown,
        "systemGray": .systemGray, "labelColor": .labelColor, "secondaryLabelColor": .secondaryLabelColor,
        "tertiaryLabelColor": .tertiaryLabelColor, "textColor": .textColor
    ]

    init(json: Data) throws {
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: json) } catch { throw Invalid(reason: Self.reason(error)) }
        let name = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else { throw Invalid(reason: "name must be 1 to 64 characters") }
        let light = try file.light.map { try Self.variant($0, "light") }
        let dark = try file.dark.map { try Self.variant($0, "dark") }
        guard let either = light ?? dark else { throw Invalid(reason: "needs a light or dark variant") }
        self.name = name
        self.light = light ?? either
        self.dark = dark ?? either
    }

    private static func variant(_ file: VariantFile, _ label: String) throws -> Variant {
        // Palette and ANSI values end up in HTML/CSS/JS, so they must be plain hex.
        func hex(_ value: String, _ field: String) throws -> String {
            let digits = value.hasPrefix("#") ? value.dropFirst() : Substring(value)
            guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                throw Invalid(reason: "\(label).\(field) is not a #RRGGBB color")
            }
            return digits.uppercased()
        }
        guard file.syntax.count == roles.count else { throw Invalid(reason: "\(label).syntax needs exactly \(roles.keys.sorted().joined(separator: ", "))") }
        var syntax: [SyntaxToken.Kind: NSColor] = [:]
        for (role, kind) in roles {
            guard let value = file.syntax[role] else { throw Invalid(reason: "\(label).syntax is missing \(role)") }
            syntax[kind] = try systemColors[value] ?? ThemePalette.color(hex(value, "syntax.\(role)"))
        }
        guard file.ansi.count == 16 else { throw Invalid(reason: "\(label).ansi needs 16 colors") }
        return Variant(palette: ThemePalette(editor: try hex(file.editor, "editor"), text: try hex(file.text, "text"),
                                             accent: try hex(file.accent, "accent"), surface: try hex(file.surface, "surface")),
                       syntax: syntax, ansi: try file.ansi.enumerated().map { try hex($1, "ansi[\($0)]") })
    }

    private static func reason(_ error: Error) -> String {
        func path(_ keys: [CodingKey]) -> String { keys.map(\.stringValue).joined(separator: ".") }
        switch error as? DecodingError {
        case .keyNotFound(let key, let context)?: return "missing \(path(context.codingPath + [key]))"
        case .typeMismatch(_, let context)?, .valueNotFound(_, let context)?: return "wrong type at \(path(context.codingPath))"
        default: return "not valid JSON"
        }
    }
}

@MainActor @Observable final class ThemeStore {
    static let shared = ThemeStore(bundled: Bundle.main.url(forResource: "Themes", withExtension: nil), user: userFolder)

    /// `~/Library/Application Support/<CFBundleName>/Themes/`.
    nonisolated static var userFolder: URL {
        let app = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Shibui"
        return URL.applicationSupportDirectory.appending(path: app, directoryHint: .isDirectory)
            .appending(path: "Themes", directoryHint: .isDirectory)
    }

    let bundled: URL?
    let user: URL
    /// "System" first, then by name. Never empty.
    private(set) var themes: [EditorTheme] = []
    /// "file.json: reason" for every skipped file.
    private(set) var errors: [String] = []

    init(bundled: URL?, user: URL) {
        self.bundled = bundled
        self.user = user
        reload()
    }

    /// Unknown names fall back to System.
    func theme(named name: String) -> EditorTheme { themes.first { $0.name == name } ?? themes[0] }

    func reload() {
        var errors: [String] = []
        var byName: [String: EditorTheme] = [:]
        for theme in Self.load(bundled, &errors) { byName[theme.name] = theme }
        guard byName["System"] != nil else { preconditionFailure("Missing or invalid bundled System theme: \(errors)") }
        for theme in Self.load(user, &errors) { byName[theme.name] = theme }
        let sorted = byName.values.sorted { a, b in
            if (a.name == "System") != (b.name == "System") { return a.name == "System" }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        // Reloads run on every activation; only publish real changes.
        if sorted != themes { themes = sorted }
        if errors != self.errors { self.errors = errors }
    }

    /// Creates the user folder and, while it holds no `.json` theme, fills it with the bundled
    /// themes as editable starting points. Never touches a folder that already has themes.
    // ponytail: copies shadow later bundled updates of the same name; add versioned re-export if themes change often.
    func exportBundledIfEmpty() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: user, withIntermediateDirectories: true)
        let json = { (folder: URL) in ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension.lowercased() == "json" } }
        guard let bundled, json(user).isEmpty else { return }
        for file in json(bundled) { try manager.copyItem(at: file, to: user.appending(path: file.lastPathComponent)) }
    }

    /// Valid `.json` themes in `folder`, by file name; other files are ignored. Within a folder
    /// the first file of a name wins.
    private static func load(_ folder: URL?, _ errors: inout [String]) -> [EditorTheme] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return [] }
        var themes: [EditorTheme] = []
        for file in files.filter({ $0.pathExtension.lowercased() == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                // Regular files only, opened without following links and non-blocking, so a symlink or
                // a FIFO swapped in after listing can't redirect or hang the read. Bounded read.
                let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { throw EditorTheme.Invalid(reason: errno == ELOOP ? "symbolic links are not loaded" : "cannot be read") }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw EditorTheme.Invalid(reason: "not a regular file") }
                let data = try handle.read(upToCount: 64 * 1024 + 1) ?? Data()
                guard data.count <= 64 * 1024 else { throw EditorTheme.Invalid(reason: "larger than 64 KB") }
                let theme = try EditorTheme(json: data)
                guard !themes.contains(where: { $0.name == theme.name }) else {
                    throw EditorTheme.Invalid(reason: "duplicate theme name \"\(theme.name)\"")
                }
                themes.append(theme)
            } catch {
                errors.append("\(file.lastPathComponent): \((error as? EditorTheme.Invalid)?.reason ?? error.localizedDescription)")
            }
        }
        return themes
    }
}
