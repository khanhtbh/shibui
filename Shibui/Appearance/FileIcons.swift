import AppKit
import SwiftUI

enum LucideSymbol: String, CaseIterable {
    case file, code = "file-code", text = "file-text", image = "file-image"
    case braces = "file-braces", terminal = "file-terminal", type = "file-type"
    case folder, folderOpen = "folder-open", ellipsis
    case dropdown = "chevrons-up-down", tabs = "list-filter"
}

struct LucideIcon: View {
    let symbol: LucideSymbol
    @MainActor private static let images: [LucideSymbol: NSImage] = Dictionary(uniqueKeysWithValues: LucideSymbol.allCases.map { symbol in
        guard let url = Bundle.main.url(forResource: symbol.rawValue, withExtension: "svg", subdirectory: "Icons"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing bundled Lucide icon: \(symbol.rawValue)")
        }
        image.isTemplate = true
        return (symbol, image)
    })

    var body: some View {
        Group {
            switch symbol {
            case .ellipsis: Image(systemName: "ellipsis")
            case .tabs: Image(systemName: "chevron.down")
            case .dropdown: Image(systemName: "chevron.up.chevron.down")
            case .folder, .folderOpen: FolderGlyph(open: symbol == .folderOpen)
            default: Image(nsImage: Self.images[symbol]!).resizable().scaledToFit()
            }
        }.frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

enum LanguageLogo: String, CaseIterable {
    case swift, python, java, javascript, typescript, kotlin, dart, c, cplusplus, csharp, rust, html5, css3

    static func detect(_ ext: String) -> LanguageLogo? {
        switch ext.lowercased() {
        case "swift": .swift
        case "py", "pyw": .python
        case "java": .java
        case "js", "jsx", "mjs", "cjs": .javascript
        case "ts", "tsx": .typescript
        case "kt", "kts": .kotlin
        case "dart": .dart
        case "c", "h": .c
        case "cc", "cpp", "cxx", "hpp": .cplusplus
        case "cs": .csharp
        case "rs": .rust
        case "html", "htm": .html5
        case "css", "scss": .css3
        default: nil
        }
    }

    @MainActor static let images: [LanguageLogo: NSImage] = Dictionary(uniqueKeysWithValues: allCases.map { logo in
        guard let url = Bundle.main.url(forResource: logo.rawValue, withExtension: "svg", subdirectory: "Icons/Languages"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing bundled language logo: \(logo.rawValue)")
        }
        return (logo, image)
    })
}

/// Restrained 6-hue palette (+ neutral) for file kinds; each hue has light/dark variants that keep >= 3:1 on the shell.
enum FileKind: CaseIterable {
    case code, text, config, image, shell, data, generic

    static func detect(_ ext: String) -> FileKind {
        switch ext.lowercased() {
        case "swift", "kt", "kts", "java", "js", "jsx", "mjs", "cjs", "ts", "tsx", "py", "pyw", "dart",
             "rs", "c", "h", "cc", "cpp", "cxx", "hpp", "cs", "html", "htm", "xml", "css", "scss": .code
        case "md", "markdown", "mmd", "txt": .text
        case "json", "yaml", "yml", "toml", "plist", "ini": .config
        case "png", "jpg", "jpeg", "gif", "svg", "webp": .image
        case "sh", "zsh", "bash", "ps1": .shell
        case "csv", "tsv", "sql", "db", "sqlite": .data
        default: .generic
        }
    }

    func color(dark: Bool) -> Color {
        let hex: String
        switch self {
        case .code: hex = dark ? "A5A3FF" : "3D3BB0"
        case .text: hex = dark ? "7FA6FF" : "2F62D0"
        case .config: hex = dark ? "F0A04B" : "B85A0A"
        case .image: hex = dark ? "F27AA6" : "B8346A"
        case .shell: hex = dark ? "5BD083" : "1F7A3D"
        case .data: hex = dark ? "4FC9BF" : "0F7F78"
        case .generic: hex = dark ? "A4A3AD" : "6B6A75"
        }
        return Color(hex: hex)
    }
}

private extension Color {
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Two-tone folder on a 16pt grid: tinted back plate, brighter front panel, crisp outline.
struct FolderGlyph: View {
    let open: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// Back plate with a tab at the top-left, on a 16pt grid.
    private static func back() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 1.5, y: 4))
        p.addArc(tangent1End: CGPoint(x: 1.5, y: 2.5), tangent2End: CGPoint(x: 3, y: 2.5), radius: 1.5)
        p.addLine(to: CGPoint(x: 5.6, y: 2.5))
        p.addLine(to: CGPoint(x: 7.2, y: 4.2))
        p.addLine(to: CGPoint(x: 12.5, y: 4.2))
        p.addArc(tangent1End: CGPoint(x: 14.5, y: 4.2), tangent2End: CGPoint(x: 14.5, y: 5.7), radius: 1.5)
        p.addLine(to: CGPoint(x: 14.5, y: 12))
        p.addArc(tangent1End: CGPoint(x: 14.5, y: 13.5), tangent2End: CGPoint(x: 13, y: 13.5), radius: 1.5)
        p.addLine(to: CGPoint(x: 3, y: 13.5))
        p.addArc(tangent1End: CGPoint(x: 1.5, y: 13.5), tangent2End: CGPoint(x: 1.5, y: 12), radius: 1.5)
        p.closeSubpath()
        return p
    }

    var body: some View {
        let tint = Color.accentColor
        let dark = scheme == .dark
        let line: CGFloat = contrast == .increased ? 1.5 : 1.1
        Canvas { ctx, _ in
            let back = Self.back()
            ctx.fill(back, with: .color(tint.opacity(dark ? 0.3 : 0.22)))
            ctx.stroke(back, with: .color(tint), style: StrokeStyle(lineWidth: line, lineJoin: .round))
            // Front panel: flat when closed, swung forward and lower when open.
            var front = Path()
            if open {
                front.move(to: CGPoint(x: 4.2, y: 7)); front.addLine(to: CGPoint(x: 15.3, y: 7))
                front.addLine(to: CGPoint(x: 13.2, y: 13.5)); front.addLine(to: CGPoint(x: 1.5, y: 13.5))
                front.closeSubpath()
            } else {
                front = Path(roundedRect: CGRect(x: 1.5, y: 6, width: 13, height: 7.5), cornerRadius: 1.5)
            }
            ctx.fill(front, with: .color(tint.opacity(dark ? 0.55 : 0.4)))
            ctx.stroke(front, with: .color(tint), style: StrokeStyle(lineWidth: line, lineJoin: .round))
        }
        .frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

/// Rounded document with folded corner and a kind-coloured label strip.
struct DocumentGlyph: View {
    let kind: FileKind
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let c = kind.color(dark: scheme == .dark)
        let line: CGFloat = contrast == .increased ? 1.5 : 1
        Canvas { ctx, _ in
            var page = Path()
            page.move(to: CGPoint(x: 4, y: 1.5)); page.addLine(to: CGPoint(x: 9.5, y: 1.5))
            page.addLine(to: CGPoint(x: 13, y: 5)); page.addLine(to: CGPoint(x: 13, y: 13))
            page.addQuadCurve(to: CGPoint(x: 11.5, y: 14.5), control: CGPoint(x: 13, y: 14.5))
            page.addLine(to: CGPoint(x: 4, y: 14.5)); page.addQuadCurve(to: CGPoint(x: 2.5, y: 13), control: CGPoint(x: 2.5, y: 14.5))
            page.addLine(to: CGPoint(x: 2.5, y: 3)); page.addQuadCurve(to: CGPoint(x: 4, y: 1.5), control: CGPoint(x: 2.5, y: 1.5))
            ctx.fill(page, with: .color(c.opacity(scheme == .dark ? 0.16 : 0.1)))
            var fold = Path()
            fold.move(to: CGPoint(x: 9.5, y: 1.5)); fold.addLine(to: CGPoint(x: 9.5, y: 5)); fold.addLine(to: CGPoint(x: 13, y: 5))
            ctx.fill(fold, with: .color(c.opacity(0.35)))
            ctx.stroke(page, with: .color(c), style: StrokeStyle(lineWidth: line, lineJoin: .round))
            ctx.stroke(fold, with: .color(c), style: StrokeStyle(lineWidth: line, lineJoin: .round))
            if kind != .generic {
                ctx.fill(Path(roundedRect: CGRect(x: 5, y: 9, width: 6, height: 3), cornerRadius: 1), with: .color(c))
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct FileTypeIcon: View {
    let url: URL?
    var body: some View {
        let fileExtension = url?.pathExtension.lowercased() ?? ""
        return Group {
            if let logo = LanguageLogo.detect(fileExtension), let image = LanguageLogo.images[logo] {
                Image(nsImage: image).resizable().scaledToFit()
            } else if fileExtension == "xcodeproj" {
                FolderGlyph(open: false)
            } else {
                DocumentGlyph(kind: .detect(fileExtension))
            }
        }
            .frame(width: 16, height: 16)
            .accessibilityLabel(fileExtension.isEmpty ? "File" : fileExtension.uppercased() + " file")
    }
}
