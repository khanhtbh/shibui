import AppKit
import SwiftUI

struct CodeOutline {
    struct Scope {
        let line: Int
        let endLine: Int
    }
    let lines: [String]
    let starts: [Int]
    let scopes: [Scope]

    init(source: String, tokens: [SyntaxToken], language: SourceLanguage? = .swift) {
        let text = source as NSString
        var starts = [0]
        var lines: [String] = []
        var offset = 0
        while offset < text.length {
            let range = text.lineRange(for: NSRange(location: offset, length: 0))
            lines.append(text.substring(with: range).trimmingCharacters(in: .newlines))
            offset = NSMaxRange(range)
            if offset < text.length { starts.append(offset) }
        }
        if lines.isEmpty || (text.length > 0 && (CharacterSet.newlines as NSCharacterSet).characterIsMember(text.character(at: text.length - 1))) {
            if !lines.isEmpty { starts.append(text.length) }
            lines.append("")
        }
        self.lines = lines
        self.starts = starts
        self.scopes = language.map {
            OutlineScanner.scopes(source: source, lines: lines, starts: starts, tokens: tokens, language: $0)
        } ?? []
    }

    func line(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    func pinnedLines(before line: Int) -> [Int] {
        Array(Set(scopes.filter { $0.line < line && $0.endLine > line }.map(\.line))).sorted().suffix(3).map { $0 }
    }
}

/// Lexical navigation only: each file format supplies the delimiters it actually uses.
/// All locations remain UTF-16 offsets into the original buffer, including CRLF files.
private enum OutlineScanner {
    typealias Scope = CodeOutline.Scope

    static func scopes(source: String, lines: [String], starts: [Int], tokens: [SyntaxToken], language: SourceLanguage) -> [Scope] {
        var units = Array(source.utf16)
        for token in tokens where token.kind == .comment || (token.kind == .string && language != .markdown) {
            // Mask literals/comments without moving any line or UTF-16 offsets. Keep a nonblank
            // marker for a string's opening quote so a standalone literal still dedents a block.
            let start = token.range.location, end = NSMaxRange(token.range)
            guard start >= 0, start < end, end <= units.count else { continue }
            for i in start..<end where units[i] != 10 && units[i] != 13 { units[i] = 32 }
            if token.kind == .string { units[start] = 95 }
        }
        let count = lines.count
        func lineText(_ i: Int) -> String {
            let start = starts[i], end = start + lines[i].utf16.count
            return String(decoding: units[start..<end], as: UTF16.self)
        }
        var scopes: [Scope] = []
        func emit(_ line: Int, _ end: Int) {
            if end > line + 1 { scopes.append(Scope(line: line, endLine: end)) }
        }
        switch language {
        case .html, .svg:
            // Quoted attribute values and comments are masked above. Scan across line breaks,
            // so multi-line opening tags pin the line with the element name, not the final `>`.
            let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
            let xml = language == .svg
            var tags: [(name: String, line: Int)] = []
            let text = String(decoding: units, as: UTF16.self) as NSString
            var line = 0
            markup.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { match, _, _ in
                guard let match else { return }
                while line + 1 < count && starts[line + 1] <= match.range.location { line += 1 }
                let tag = text.substring(with: match.range(at: 2)), name = xml ? tag : tag.lowercased()
                if match.range(at: 1).length != 0 {
                    if let last = tags.lastIndex(where: { $0.name == name }) {
                        for entry in tags[last...] { emit(entry.line, line) }
                        tags.removeSubrange(last...)
                    }
                } else if match.range(at: 3).length == 0 && (xml || !void.contains(name)) {
                    tags.append((name, line))
                }
            }
            for entry in tags { emit(entry.line, count) }
        case .markdown:
            var headings: [(depth: Int, line: Int)] = []
            var fence: (character: Character, width: Int)?
            for i in lines.indices {
                let raw = lineText(i), text = raw.drop(while: { $0 == " " })
                guard raw.prefix(while: { $0 == " " }).count <= 3, let first = text.first else { continue }
                if first == "`" || first == "~" {
                    let width = text.prefix(while: { $0 == first }).count
                    if let f = fence {
                        if first == f.character && width >= f.width && text.dropFirst(width).allSatisfy(\.isWhitespace) { fence = nil }
                    } else if width >= 3 { fence = (first, width) }
                    continue
                }
                guard fence == nil else { continue }
                let level = text.prefix(while: { $0 == "#" }).count
                guard (1...6).contains(level), text.dropFirst(level).first?.isWhitespace == true else { continue }
                while let last = headings.last, last.depth >= level { emit(last.line, i); headings.removeLast() }
                headings.append((level, i))
            }
            for entry in headings { emit(entry.line, count) }
        case .python, .yaml, .plain:
            var blocks: [(indent: Int, line: Int)] = []
            var pending: (indent: Int, line: Int)?
            for i in lines.indices {
                let raw = lineText(i), trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $1 == "\t" ? ($0 / 8 + 1) * 8 : $0 + 1 }
                while let last = blocks.last, indent <= last.indent { emit(last.line, i); blocks.removeLast() }
                if let previous = pending, indent > previous.indent { blocks.append(previous) }
                let candidate = language != .python || trimmed.hasSuffix(":")
                pending = candidate ? (indent, i) : nil
            }
            for entry in blocks { emit(entry.line, count) }
        case .shell:
            var blocks: [(closer: String, line: Int)] = []
            for i in lines.indices {
                let text = lineText(i)
                for command in text.split(separator: ";") {
                    switch command.split(whereSeparator: \.isWhitespace).first {
                    case "if": blocks.append(("fi", i))
                    case "for", "select", "while", "until": blocks.append(("done", i))
                    case "case": blocks.append(("esac", i))
                    case let end? where blocks.last?.closer == String(end):
                        if let entry = blocks.popLast() { emit(entry.line, i) }
                    default: break
                    }
                }
            }
            for entry in blocks { emit(entry.line, count) }
        case .sql:
            // Pin multi-line statements (SELECT/WITH/CREATE/etc.), including their final line.
            // Semicolons inside SQL strings/comments were masked with the syntax tokens.
            var statement: Int?
            for i in lines.indices {
                for part in lineText(i).split(separator: ";", omittingEmptySubsequences: false).enumerated() {
                    if part.offset != 0, let start = statement { emit(start, i + 1); statement = nil }
                    if statement == nil, !part.element.allSatisfy(\.isWhitespace) { statement = i }
                }
            }
            if let start = statement { emit(start, count) }
        default: break
        }
        // C-family languages, CSS, PowerShell, JSON containers, and shell functions.
        if ![.html, .svg, .markdown, .python, .plain, .sql].contains(language) {
            let arrays = language == .json || language == .yaml
            var delimiters: [(closer: UInt16, line: Int)] = []
            var i = 0
            for (offset, unit) in units.enumerated() {
                while i + 1 < count && starts[i + 1] <= offset { i += 1 }
                if unit == 123 || (arrays && unit == 91) {
                    delimiters.append((unit == 123 ? 125 : 93, i))
                } else if unit == delimiters.last?.closer, let last = delimiters.popLast() { emit(last.line, i) }
            }
            for entry in delimiters { emit(entry.line, count) }
        }
        return scopes
    }

    private static let markup = try! NSRegularExpression(pattern: #"<(/?)([A-Za-z][\w:.-]*)\b[^<>]*?(/?)\s*>"#)
}

@MainActor final class CodeScrollView: NSScrollView {
    var outline = CodeOutline(source: "", tokens: [])
    struct MapStroke {
        let column: CGFloat
        let width: CGFloat
    }
    var mapStrokes: [[MapStroke]] = [[]]
    /// Git working-tree changes keyed by 1-based line; drawn as gutter bars and map ticks.
    var gitMarks = Git.LineMarks() {
        didSet {
            guard gitMarks != oldValue else { return }
            verticalRulerView?.needsDisplay = true
            map.needsDisplay = true
        }
    }
    var gitHunk: ((Int, Bool) -> Void)?
    private let map = CodeMapView()
    private let headers = ScopeHeaderView()
    private var refreshing = false
    private var tiling = false

    func installNavigation(for text: NSTextView) {
        verticalRulerView = LineNumberRuler(scrollView: self, orientation: .verticalRuler)
        hasVerticalRuler = true
        rulersVisible = true
        map.editor = self
        headers.editor = self
        addSubview(map)
        addSubview(headers)
        tile()
        map.setAccessibilityLabel("Code map")
        headers.setAccessibilityLabel("Enclosing code scopes")
    }

    /// Width a wrapped document may use. The ruler overlays the clip view through a content
    /// inset, so the clip view's own width is that much wider than what is visible.
    var documentWidth: CGFloat {
        max(0, contentView.bounds.width - contentView.contentInsets.left - contentView.contentInsets.right)
    }

    override func tile() {
        guard !tiling else { return }
        tiling = true
        defer { tiling = false }
        let width: CGFloat = bounds.width >= 420 ? 76 : 0
        // super.tile() hands the clip view the map's width before it is taken back below. A wrapping
        // text view follows both steps and re-wraps the whole document, on every tile and so on
        // every keystroke. Detach its container so it only ever sees the final width.
        let text = map.superview == nil ? nil : documentView as? NSTextView
        let wraps = text?.textContainer?.widthTracksTextView == true
        if wraps { text?.textContainer?.widthTracksTextView = false }
        super.tile()
        guard map.superview != nil else { return }
        var frame = contentView.frame
        frame.size.width = max(0, bounds.width - frame.minX - width - (scrollerStyle == .legacy && hasVerticalScroller ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0))
        if contentView.frame != frame { contentView.frame = frame }
        if wraps, let text, let container = text.textContainer {
            let target = documentWidth
            if abs(text.frame.width - target) > 0.5 { text.setFrameSize(NSSize(width: target, height: text.frame.height)) }
            let wrapWidth = max(0, target - 2 * text.textContainerInset.width)
            if abs(container.containerSize.width - wrapWidth) > 0.5 { container.containerSize.width = wrapWidth }
            container.widthTracksTextView = true
        }
        map.frame = NSRect(x: frame.maxX, y: frame.minY, width: width, height: frame.height)
        headers.frame = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 0)
        refreshNavigation()
    }

    func updateNavigation(source: String, tokens: [SyntaxToken], language: SourceLanguage? = .swift) {
        outline = CodeOutline(source: source, tokens: tokens, language: language)
        let rulerWidth = max(48, CGFloat(String(outline.lines.count).count) * 9 + 18)
        if verticalRulerView?.ruleThickness != rulerWidth { verticalRulerView?.ruleThickness = rulerWidth }
        mapStrokes = Array(repeating: [], count: outline.lines.count)
        for token in tokens {
            let first = outline.line(at: token.range.location)
            let last = outline.line(at: max(token.range.location, NSMaxRange(token.range) - 1))
            for line in first...last {
                guard mapStrokes[line].count < 24 else { continue }
                let start = max(outline.starts[line], token.range.location)
                let end = min(outline.starts[line] + outline.lines[line].utf16.count, NSMaxRange(token.range))
                guard end > start else { continue }
                mapStrokes[line].append(MapStroke(column: CGFloat(start - outline.starts[line]), width: CGFloat(end - start)))
            }
        }
        refreshNavigation()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        refreshNavigation()
    }

    func visibleLines() -> ClosedRange<Int> {
        guard let text = documentView as? NSTextView,
              let layout = text.layoutManager, let container = text.textContainer else { return 0...0 }
        var rect = contentView.bounds
        rect.origin.x -= text.textContainerOrigin.x
        rect.origin.y -= text.textContainerOrigin.y
        let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return outline.line(at: characters.location)...outline.line(at: NSMaxRange(characters))
    }

    func refreshNavigation() {
        guard !refreshing, let text = documentView as? NSTextView else { return }
        refreshing = true
        defer { refreshing = false }
        verticalRulerView?.needsDisplay = true
        map.needsDisplay = true
        let pinned = outline.pinnedLines(before: visibleLines().lowerBound)
        headers.lines = pinned
        let height = CGFloat(pinned.count) * ceil((text.font?.pointSize ?? 14) * 1.5)
        headers.frame = NSRect(x: contentView.frame.minX, y: contentView.frame.minY, width: contentView.frame.width, height: height)
        headers.needsDisplay = true
    }

    func reveal(line: Int) {
        guard let text = documentView as? NSTextView, outline.starts.indices.contains(line),
              let layout = text.layoutManager, let container = text.textContainer else { return }
        let position = outline.starts[line]
        layout.ensureLayout(forCharacterRange: NSRange(location: position, length: 0))
        let rect = position < (text.string as NSString).length
            ? layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: position), effectiveRange: nil)
            : layout.extraLineFragmentRect
        let headerHeight = CGFloat(outline.pinnedLines(before: line).count) * ceil((text.font?.pointSize ?? 14) * 1.5)
        let maximumY = max(0, layout.usedRect(for: container).height + text.textContainerInset.height * 2 - contentView.bounds.height)
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: min(maximumY, max(0, rect.minY + text.textContainerOrigin.y - headerHeight))))
        reflectScrolledClipView(contentView)
        refreshNavigation()
    }
}

@MainActor final class LineNumberRuler: NSRulerView {
    /// The changed run under the pointer: its rows, the line the actions target, and the pointer's y.
    private var hover: (line: Int, top: CGFloat, bottom: CGFloat, y: CGFloat)?
    private var tracking: NSTrackingArea?
    /// Two buttons plus gaps fill the 48pt minimum gutter.
    private static let buttonSize: CGFloat = 20

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        setHover(changedRun(at: y).map { ($0.line, $0.top, $0.bottom, y) })
    }
    override func mouseExited(with event: NSEvent) { setHover(nil) }

    private func setHover(_ value: (line: Int, top: CGFloat, bottom: CGFloat, y: CGFloat)?) {
        guard value?.line != hover?.line || value?.top != hover?.top || value?.y != hover?.y else { return }
        hover = value
        needsDisplay = true
    }

    /// Stage and Discard sit side by side, centred on the pointer's row and kept inside the run.
    private func buttonRects() -> (stage: NSRect, discard: NSRect)? {
        guard let hover else { return nil }
        let size = Self.buttonSize
        let low = hover.top, high = max(hover.bottom, hover.top + size) - size
        let y = min(high, max(low, hover.y - size / 2))
        return (NSRect(x: 5, y: y, width: size, height: size), NSRect(x: 5 + size + 2, y: y, width: size, height: size))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hover, let rects = buttonRects(), let action = (scrollView as? CodeScrollView)?.gitHunk else {
            return super.mouseDown(with: event)
        }
        if rects.stage.contains(point) { action(hover.line, true) }
        else if rects.discard.contains(point) { action(hover.line, false) }
        else { super.mouseDown(with: event) }
    }

    /// Consecutive same-kind changed lines form one run (one git hunk), matching the drawn bar.
    private func changedRun(at y: CGFloat) -> (line: Int, top: CGFloat, bottom: CGFloat)? {
        guard let scroll = scrollView as? CodeScrollView, scroll.gitHunk != nil else { return nil }
        let runs = visibleRuns()
        // Keep the run while the pointer is over its buttons, even below a one-line run.
        return runs.first { y >= $0.top - 3 && y <= max($0.bottom, $0.top + Self.buttonSize + 2) }
    }

    private func visibleRuns() -> [(line: Int, top: CGFloat, bottom: CGFloat)] {
        guard let scroll = scrollView as? CodeScrollView, let text = scroll.documentView as? NSTextView,
              let layout = text.layoutManager else { return [] }
        let total = (text.string as NSString).length
        var runs: [(line: Int, top: CGFloat, bottom: CGFloat)] = []
        var previous: (number: Int, change: Git.LineChange)?
        for line in scroll.visibleLines() {
            guard let change = scroll.gitMarks.changes[line + 1] else { previous = nil; continue }
            let position = scroll.outline.starts[line]
            var first = layout.extraLineFragmentRect, last = first
            if position < total {
                first = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: position), effectiveRange: nil)
                let end = min(total - 1, position + max(0, scroll.outline.lines[line].utf16.count - 1))
                last = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: end), effectiveRange: nil)
            }
            let top = convert(NSPoint(x: 0, y: first.minY + text.textContainerOrigin.y), from: text).y
            let bottom = convert(NSPoint(x: 0, y: last.maxY + text.textContainerOrigin.y), from: text).y
            if change != .removedBefore, let previous, previous.change == change, previous.number == line, !runs.isEmpty {
                runs[runs.count - 1].bottom = max(runs[runs.count - 1].bottom, bottom)
            } else {
                runs.append((line + 1, top, change == .removedBefore ? top + 3 : bottom))
            }
            previous = (line + 1, change)
        }
        return runs
    }

    private func drawHunkButtons() {
        guard let rects = buttonRects() else { return }
        for (rect, symbol, label, tint) in [(rects.stage, "plus", "Stage Change", Git.Color.added),
                                            (rects.discard, "arrow.uturn.backward", "Discard Change", Git.Color.removed)] {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.set()
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            NSGraphicsContext.restoreGraphicsState()
            tint.withAlphaComponent(0.6).setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).stroke()
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config) else { continue }
            let tinted = NSImage(size: image.size, flipped: false) { bounds in
                image.draw(in: bounds)
                tint.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                                   width: image.size.width, height: image.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let scroll = scrollView as? CodeScrollView, let text = scroll.documentView as? NSTextView,
              let layout = text.layoutManager else { return }
        text.backgroundColor.setFill()
        bounds.fill()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: max(10, (text.font?.pointSize ?? 14) - 3), weight: .regular),
            .foregroundColor: contrast ? NSColor.labelColor : NSColor.secondaryLabelColor.withAlphaComponent(0.75)
        ]
        let total = (text.string as NSString).length
        // Consecutive same-kind changed lines merge into one continuous bar.
        var run: (change: Git.LineChange, top: CGFloat, bottom: CGFloat)?
        func flush() {
            guard let open = run else { return }
            drawGitMark(open.change, top: open.top, bottom: open.bottom, contrast: contrast)
            run = nil
        }
        for line in scroll.visibleLines() {
            let position = scroll.outline.starts[line]
            var first = layout.extraLineFragmentRect
            var last = first
            if position < total {
                first = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: position), effectiveRange: nil)
                let end = min(total - 1, position + max(0, scroll.outline.lines[line].utf16.count - 1))
                last = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: end), effectiveRange: nil)
            }
            let top = convert(NSPoint(x: 0, y: first.minY + text.textContainerOrigin.y), from: text).y
            let bottom = convert(NSPoint(x: 0, y: last.maxY + text.textContainerOrigin.y), from: text).y
            // Wrapped continuation rows get no number: only the first row is labelled.
            let label = "\(line + 1)" as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attributes).width - 12, y: top), withAttributes: attributes)
            guard let change = scroll.gitMarks.changes[line + 1] else { flush(); continue }
            if change == .removedBefore {
                flush()
                drawGitMark(change, top: top, bottom: bottom, contrast: contrast)
            } else if let open = run, open.change == change {
                run?.bottom = max(open.bottom, bottom)
            } else {
                flush()
                run = (change, top, bottom)
            }
        }
        flush()
        drawHunkButtons()
    }

    /// Thin bar on the gutter's left edge (green added, blue modified) and a small red wedge
    /// where lines were removed. Increase Contrast widens the bar.
    private func drawGitMark(_ change: Git.LineChange, top: CGFloat, bottom: CGFloat, contrast: Bool) {
        let width: CGFloat = contrast ? 4 : 3
        switch change {
        case .added:
            Git.Color.added.setFill()
            NSRect(x: 2, y: top, width: width, height: bottom - top).fill()
        case .modified:
            // Solid like the reference. Added vs modified is also spelled out as +N / ~N in the
            // status bar, so colour is not the only carrier.
            Git.Color.modified.setFill()
            NSRect(x: 2, y: top, width: width, height: bottom - top).fill()
        case .removedBefore:
            Git.Color.removed.setFill()
            let wedge = NSBezierPath()
            wedge.move(to: NSPoint(x: 2, y: top - 3))
            wedge.line(to: NSPoint(x: 6, y: top))
            wedge.line(to: NSPoint(x: 2, y: top + 3))
            wedge.close()
            wedge.fill()
        }
    }
}


@MainActor final class ScopeHeaderView: NSView {
    weak var editor: CodeScrollView?
    var lines: [Int] = []
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let editor, let text = editor.documentView as? NSTextView, !lines.isEmpty else { return }
        text.backgroundColor.setFill()
        bounds.fill()
        let height = bounds.height / CGFloat(lines.count)
        for (index, line) in lines.enumerated() {
            guard editor.outline.lines.indices.contains(line) else { continue }
            let label = NSMutableAttributedString(string: "\(line + 1)   ", attributes: [
                .font: text.font ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let range = NSRange(location: editor.outline.starts[line], length: editor.outline.lines[line].utf16.count)
            if let storage = text.textStorage, NSMaxRange(range) <= storage.length {
                label.append(storage.attributedSubstring(from: range))
            }
            label.draw(in: NSRect(x: CodeInsets.source.width, y: CGFloat(index) * height + 2,
                                  width: max(0, bounds.width - 2 * CodeInsets.source.width), height: height))
        }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
    override func mouseDown(with event: NSEvent) {
        guard !lines.isEmpty else { return }
        let row = Int(convert(event.locationInWindow, from: nil).y / (bounds.height / CGFloat(lines.count)))
        if lines.indices.contains(row) { editor?.reveal(line: lines[row]) }
    }
}

/// The ruler already supplies a gutter. Use one small inset for both source and sticky text.
private enum CodeInsets {
    static let source = NSSize(width: 18, height: 12)
    static let mapHorizontal: CGFloat = 8
}

struct CodeMapLayout {
    let content: CGRect
    let step: CGFloat
    let lines: Int

    init(bounds: CGRect, lines: Int) {
        let x = min(bounds.width / 2, CodeInsets.mapHorizontal)
        let y = min(bounds.height / 2, CodeInsets.source.height)
        content = bounds.insetBy(dx: x, dy: y)
        self.lines = max(1, lines)
        step = min(3, content.height / CGFloat(self.lines))
    }

    func y(for line: Int) -> CGFloat { content.minY + CGFloat(line) * step }
    func line(at y: CGFloat) -> Int {
        guard step > 0 else { return 0 }
        return Int(min(CGFloat(lines - 1), max(0, (y - content.minY) / step)))
    }
}

@MainActor final class CodeMapView: NSView {
    weak var editor: CodeScrollView?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let editor, let text = editor.documentView as? NSTextView, bounds.width > 0 else { return }
        text.backgroundColor.setFill()
        bounds.fill()
        let count = editor.outline.lines.count
        let layout = CodeMapLayout(bounds: bounds, lines: count)
        let area = layout.content
        guard !area.isEmpty else { return }
        let step = max(1, Int(ceil(Double(count) / max(1, Double(area.height / 2)))))
        let scale = layout.step
        for line in stride(from: 0, to: count, by: step) {
            let value = editor.outline.lines[line]
            let indent = value.prefix { $0 == " " || $0 == "\t" }.count
            let width = min(area.width, CGFloat(value.utf16.count) * 0.75)
            guard width > CGFloat(indent) * 0.75 else { continue }
            text.insertionPointColor.withAlphaComponent(0.45).setFill()
            NSRect(x: area.minX + CGFloat(indent) * 0.75, y: layout.y(for: line),
                   width: width - CGFloat(indent) * 0.75, height: max(1, scale - 1)).fill()
            guard editor.mapStrokes.indices.contains(line) else { continue }
            for stroke in editor.mapStrokes[line] {
                let x = area.minX + stroke.column * 0.75
                guard x < area.maxX else { continue }
                let offset = editor.outline.starts[line] + Int(stroke.column)
                guard offset < (text.textStorage?.length ?? 0) else { continue }
                let color = text.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor ?? .labelColor
                color.withAlphaComponent(0.8).setFill()
                NSRect(x: x, y: layout.y(for: line), width: min(stroke.width * 0.75, area.maxX - x), height: max(1, scale - 1)).fill()
            }
        }
        // Git changes: thin ticks near the map's leading edge for each changed line.
        let tick: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 3 : 2
        for (number, change) in editor.gitMarks.changes where number >= 1 && number <= count {
            switch change {
            case .added: Git.Color.added.setFill()
            case .modified: Git.Color.modified.setFill()
            case .removedBefore: Git.Color.removed.setFill()
            }
            NSRect(x: 2, y: layout.y(for: number - 1), width: tick, height: max(2, scale)).fill()
        }
        let visible = editor.visibleLines()
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSRect(x: area.minX, y: layout.y(for: visible.lowerBound), width: area.width,
               height: max(8, CGFloat(visible.count) * scale)).intersection(area).fill()
        // Lighter than the pane divider so the map edge reads as secondary.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(0.45)
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    override func mouseDown(with event: NSEvent) { navigate(event) }
    override func mouseDragged(with event: NSEvent) { navigate(event) }
    private func navigate(_ event: NSEvent) {
        guard let editor else { return }
        let layout = CodeMapLayout(bounds: bounds, lines: editor.outline.lines.count)
        editor.reveal(line: layout.line(at: convert(event.locationInWindow, from: nil).y))
    }
}

struct EditorReveal: Equatable {
    /// 1-based line; clamped to the last line.
    let line: Int
    /// 1-based UTF-16 column; clamped to the line length (excluding the newline).
    let column: Int
    let id: UUID
}

struct SwiftEditor: NSViewRepresentable {
    let documentID: UUID
    let initialText: String
    let changed: (String) -> Void
    var language: SourceLanguage = .swift
    var isActive = true
    var reloadVersion = 0
    var reveal: EditorReveal? = nil
    /// Git working-tree line changes for this file; empty when not in a repository.
    var gitMarks = Git.LineMarks()
    /// Reports the caret's 1-based line (for blame). Not called while multiple carets are active.
    var caretLine: ((Int) -> Void)? = nil
    /// Reports the primary caret's 1-based line and column (UTF-16 units) on every selection change.
    var caretPosition: ((Int, Int) -> Void)? = nil
    /// When set, the editor context menu offers "Preview".
    var showPreview: (() -> Void)? = nil
    var previewInTab: (() -> Void)? = nil
    /// Stage (true) or discard (false) the git change covering a 1-based line, from the gutter.
    var gitHunk: ((Int, Bool) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("editor.font") private var font = "System Monospaced"
    @AppStorage("editor.size") private var size = 14.0
    @AppStorage("editor.tabWidth") private var tabWidth = 4
    @AppStorage("editor.wrap") private var wrap = true

    func makeCoordinator() -> Coordinator { Coordinator(changed: changed) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CodeScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = CodeTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.textContainerInset = CodeInsets.source
        view.textContainer?.lineFragmentPadding = 0
        // Lay out only what is on screen (plus what AppKit fills in idle time) instead of the whole
        // file before the first frame: glyph generation for every line dominated opening big files.
        view.layoutManager?.allowsNonContiguousLayout = true
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.backgroundColor = .textBackgroundColor
        view.setAccessibilityLabel("Swift source editor")
        view.delegate = context.coordinator
        scroll.documentView = view
        scroll.installNavigation(for: view)
        context.coordinator.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.changed = changed
        let coordinator = context.coordinator
        // Inactive tabs sit in a ZStack at opacity 0, which still keeps their GPU backing stores
        // (text, gutter, minimap: ~13–24 MB per tab at 2x). Hidden views release them.
        if scroll.isHidden == isActive { scroll.isHidden = !isActive }
        if coordinator.isActive != isActive {
            coordinator.isActive = isActive
            if isActive {
                Task { @MainActor [weak view, weak coordinator] in
                    guard let view, coordinator?.isActive == true else { return }
                    view.window?.makeFirstResponder(view)
                }
            } else if view.window?.firstResponder === view {
                view.window?.makeFirstResponder(nil)
            }
        }
        let currentTheme = ThemeStore.shared.theme(named: theme)
        // Compare content, not name: a reloaded theme file keeps its name.
        let styleChanged = coordinator.theme != currentTheme || coordinator.language != language
        coordinator.theme = currentTheme
        coordinator.dark = colorScheme == .dark
        coordinator.language = language
        coordinator.tabWidth = [2, 4, 8].contains(tabWidth) ? tabWidth : 4
        (view as? CodeTextView)?.indentationWidth = coordinator.tabWidth
        (view as? CodeTextView)?.language = language
        (view as? CodeTextView)?.showPreview = showPreview
        (view as? CodeTextView)?.previewInTab = previewInTab
        let pointSize = min(32, max(10, size))
        let selectedFont = font == "System Monospaced" ? nil : NSFont(name: font, size: pointSize)
        let resolvedFont = selectedFont ?? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        let fontChanged = view.font != resolvedFont
        if fontChanged { view.font = resolvedFont }
        let palette = currentTheme.palette(dark: colorScheme == .dark)
        let foreground = ThemePalette.color(palette.text)
        let appearanceChanged = coordinator.foreground != foreground
        coordinator.foreground = foreground
        // Code always sits on an opaque card (HIG: no glass in the content layer).
        view.backgroundColor = ThemePalette.color(palette.editor)
        scroll.backgroundColor = view.backgroundColor
        view.insertionPointColor = foreground
        // Typed text takes `textColor`; keeping it on the theme means new characters need no
        // recolouring (and so no relayout). Setting it recolours everything, and the highlight
        // that every appearance change triggers below restores the token colours.
        if appearanceChanged { view.textColor = foreground }
        scroll.hasHorizontalScroller = !wrap
        view.isHorizontallyResizable = !wrap
        view.textContainer?.widthTracksTextView = wrap
        // tile() sizes the clip view excluding the minimap; wrap to that width, never the full pane.
        scroll.tile()
        if wrap {
            let width = (scroll as? CodeScrollView)?.documentWidth ?? scroll.contentView.bounds.width
            if abs(view.frame.width - width) > 0.5 { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        } else { view.textContainer?.containerSize.width = CGFloat.greatestFiniteMagnitude }
        if context.coordinator.documentID != documentID {
            context.coordinator.documentID = documentID
            view.string = initialText
            view.undoManager?.removeAllActions()
            context.coordinator.highlight()
        } else if coordinator.reloadVersion != reloadVersion {
            let selection = view.selectedRange()
            let origin = scroll.contentView.bounds.origin
            view.string = initialText
            view.undoManager?.removeAllActions()
            view.setSelectedRange(NSRange(location: min(selection.location, (initialText as NSString).length), length: 0))
            scroll.contentView.scroll(to: origin)
            coordinator.highlight()
        } else if styleChanged || appearanceChanged || fontChanged {
            coordinator.highlight()
        }
        coordinator.reloadVersion = reloadVersion
        if isActive, let reveal, reveal.id != coordinator.revealID, let code = view as? CodeTextView {
            coordinator.revealID = reveal.id
            code.reveal(line: reveal.line, column: reveal.column)
            if code.window == nil {
                Task { @MainActor [weak code] in code?.revealSelection() }
            }
        }
        (scroll as? CodeScrollView)?.gitMarks = gitMarks
        (scroll as? CodeScrollView)?.gitHunk = gitHunk
        context.coordinator.caretLine = caretLine
        context.coordinator.caretPosition = caretPosition
        (scroll as? CodeScrollView)?.refreshNavigation()

        }

        @MainActor final class CodeTextView: NSTextView {
            private var primaryLocation: Int?
            private var multipleRanges: [NSValue]?
            private var preservingRanges = false
            var showPreview: (() -> Void)?
        var previewInTab: (() -> Void)?

            override func menu(for event: NSEvent) -> NSMenu? {
                let menu = super.menu(for: event)?.copy() as? NSMenu ?? NSMenu()
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                let item = NSMenuItem(title: "Preview", action: #selector(previewFromMenu), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            let previewTab = NSMenuItem(title: "Preview in New Tab", action: #selector(previewInNewTab), keyEquivalent: "")
            previewTab.target = self
            menu.addItem(previewTab)
                // Same actions as the gutter's hover buttons, reachable by keyboard and VoiceOver.
                if let scroll = enclosingScrollView as? CodeScrollView, scroll.gitHunk != nil {
                    menu.addItem(.separator())
                    for (title, action) in [("Stage Change", #selector(stageFromMenu)), ("Discard Change…", #selector(discardFromMenu))] {
                        let git = NSMenuItem(title: title, action: action, keyEquivalent: "")
                        git.target = self
                        menu.addItem(git)
                    }
                }
                return menu
            }

            /// 1-based caret line when it carries a git change mark.
            private var changedCaretLine: Int? {
                guard let scroll = enclosingScrollView as? CodeScrollView else { return nil }
                let line = scroll.outline.line(at: selectedRange().location) + 1
                return scroll.gitMarks.changes[line] != nil ? line : nil
            }

            override func validateMenuItem(_ item: NSMenuItem) -> Bool {
                if item.action == #selector(previewInNewTab) { return previewInTab != nil }
            if item.action == #selector(previewFromMenu) { return showPreview != nil }
                if item.action == #selector(stageFromMenu) || item.action == #selector(discardFromMenu) { return changedCaretLine != nil }
                return super.validateMenuItem(item)
            }

            @objc private func stageFromMenu() { if let line = changedCaretLine { (enclosingScrollView as? CodeScrollView)?.gitHunk?(line, true) } }
            @objc private func discardFromMenu() { if let line = changedCaretLine { (enclosingScrollView as? CodeScrollView)?.gitHunk?(line, false) } }

            @objc private func previewInNewTab() { previewInTab?() }
        @objc private func previewFromMenu() { showPreview?() }

            override var selectedRanges: [NSValue] {
                get { multipleRanges ?? super.selectedRanges }
                set {
                    multipleRanges = newValue.count > 1 ? newValue : nil
                    preservingRanges = true
                    super.selectedRanges = newValue
                    preservingRanges = false
                    needsDisplay = true
                }
            }

            override func setSelectedRange(_ charRange: NSRange) {
                if !preservingRanges { multipleRanges = nil }
                super.setSelectedRange(charRange)
            }

            override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
                if !preservingRanges { multipleRanges = nil }
                super.setSelectedRange(charRange, affinity: affinity, stillSelecting: flag)
            }

            private var ranges: [NSRange] { selectedRanges.map(\.rangeValue).sorted { $0.location < $1.location } }

            func reveal(line: Int, column: Int) {
                let source = string as NSString
                let outline = CodeOutline(source: string, tokens: [], language: nil)
                let index = min(max(0, line - 1), outline.starts.count - 1)
                let start = outline.starts[index]
                var end = index + 1 < outline.starts.count ? outline.starts[index + 1] : source.length
                while end > start && CharacterSet.newlines.contains(UnicodeScalar(source.character(at: end - 1)) ?? " ") { end -= 1 }
                setSelectedRange(NSRange(location: start + min(max(0, column - 1), end - start), length: 0))
                revealSelection()
            }

            func revealSelection() {
                scrollRangeToVisible(selectedRange())
                window?.makeFirstResponder(self)
            }

            private func addRange(_ range: NSRange) {
                let current = ranges
                guard !current.contains(range), !current.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
                if primaryLocation == nil { primaryLocation = selectedRange().location }
                selectedRanges = (current + [range]).sorted { $0.location < $1.location }.map(NSValue.init(range:))
                needsDisplay = true
            }

            @objc func addNextOccurrence(_ sender: Any?) {
                guard !hasMarkedText() else { return }
                let source = string as NSString
                var primary = selectedRange()
                if primary.length == 0 {
                    let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
                    var start = min(primary.location, source.length)
                    var end = start
                    while start > 0, let scalar = UnicodeScalar(source.character(at: start - 1)), word.contains(scalar) { start -= 1 }
                    while end < source.length, let scalar = UnicodeScalar(source.character(at: end)), word.contains(scalar) { end += 1 }
                    primary = NSRange(location: start, length: end - start)
                    setSelectedRange(primary)
                    primaryLocation = start
                    return
                }
                let needle = source.substring(with: primary)
                let last = ranges.last.map(NSMaxRange) ?? NSMaxRange(primary)
                for search in [NSRange(location: last, length: source.length - last), NSRange(location: 0, length: last)] {
                    var remaining = search
                    while remaining.length > 0 {
                        let found = source.range(of: needle, range: remaining)
                        guard found.location != NSNotFound else { break }
                        if !ranges.contains(where: { NSIntersectionRange($0, found).length > 0 }) {
                            addRange(found); scrollRangeToVisible(found); return
                        }
                        let next = NSMaxRange(found)
                        remaining = NSRange(location: next, length: NSMaxRange(search) - next)
                    }
                }
            }

            @objc func addCaretAbove(_ sender: Any?) { addCaret(offset: -1) }
            @objc func addCaretBelow(_ sender: Any?) { addCaret(offset: 1) }
            private func addCaret(offset: Int) {
                guard !hasMarkedText() else { return }
                let source = string as NSString
                let outline = CodeOutline(source: string, tokens: [], language: nil)
                let origin = offset > 0 ? ranges.last!.location : ranges.first!.location
                let row = outline.line(at: origin)
                let next = row + offset
                guard outline.starts.indices.contains(next) else { return }
                let start = outline.starts[next]
                var end = next + 1 < outline.starts.count ? outline.starts[next + 1] : source.length
                while end > start && CharacterSet.newlines.contains(UnicodeScalar(source.character(at: end - 1)) ?? " ") { end -= 1 }
                addRange(NSRange(location: start + min(origin - outline.starts[row], end - start), length: 0))
            }

            override func mouseDown(with event: NSEvent) {
                if event.modifierFlags.contains(.option), !hasMarkedText() {
                    let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
                    addRange(NSRange(location: index, length: 0))
                } else { primaryLocation = nil; super.mouseDown(with: event) }
            }

            override func keyDown(with event: NSEvent) {
                if event.keyCode == 53, ranges.count > 1 {
                    let primary = ranges.first { $0.location == primaryLocation } ?? ranges[0]
                    setSelectedRange(primary); primaryLocation = nil; needsDisplay = true
                } else {
                    if [123, 124, 125, 126].contains(event.keyCode), ranges.count > 1 {
                        setSelectedRange(ranges.first { $0.location == primaryLocation } ?? ranges[0])
                        primaryLocation = nil
                    }
                    super.keyDown(with: event)
                }
            }

            private func replaceMultiple(_ edits: [NSRange], with replacements: [String]) {
                guard isEditable else { return }
                let manager = undoManager
                manager?.disableUndoRegistration()
                let permitted = shouldChangeText(inRanges: edits.map(NSValue.init(range:)), replacementStrings: replacements)
                manager?.enableUndoRegistration()
                guard permitted else { return }
                let old = string
                let oldRanges = selectedRanges
                undoManager?.beginUndoGrouping()
                undoManager?.registerUndo(withTarget: self) { view in view.restoreMultiEdit(old, ranges: oldRanges) }
                manager?.disableUndoRegistration()
                textStorage?.beginEditing()
                for (range, text) in zip(edits, replacements).reversed() { textStorage?.replaceCharacters(in: range, with: text) }
                textStorage?.endEditing()
                var delta = 0
                let nextRanges = zip(edits, replacements).map { range, replacement in
                    let length = (replacement as NSString).length
                    let caret = NSRange(location: range.location + delta + length, length: 0)
                    delta += length - range.length
                    return NSValue(range: caret)
                }
                didChangeText()
                selectedRanges = nextRanges
                manager?.enableUndoRegistration()
                undoManager?.endUndoGrouping()
                needsDisplay = true
            }

            private func restoreMultiEdit(_ value: String, ranges: [NSValue]) {
                let previous = string
                let selections = selectedRanges
                undoManager?.registerUndo(withTarget: self) { $0.restoreMultiEdit(previous, ranges: selections) }
                undoManager?.disableUndoRegistration()
                string = value
                didChangeText()
                selectedRanges = ranges
                undoManager?.enableUndoRegistration()
            }

            override func insertText(_ insertString: Any, replacementRange: NSRange) {
                guard ranges.count > 1, !hasMarkedText(), replacementRange.location == NSNotFound else {
                    super.insertText(insertString, replacementRange: replacementRange); return
                }

                let value = (insertString as? NSAttributedString)?.string ?? (insertString as? String ?? "")
                replaceMultiple(ranges, with: Array(repeating: value, count: ranges.count))
            }

            override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
                if ranges.count > 1 {
                    setSelectedRange(ranges.first { $0.location == primaryLocation } ?? ranges[0])
                    primaryLocation = nil
                }
                super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            }

            override func insertNewline(_ sender: Any?) {
                guard ranges.count > 1, !hasMarkedText() else { super.insertNewline(sender); return }
                let source = string as NSString
                let values = ranges.map { range in
                    let start = source.lineRange(for: NSRange(location: range.location, length: 0)).location
                    let prefix = source.substring(with: NSRange(location: start, length: range.location - start)).prefix { $0 == " " || $0 == "\t" }
                    return "\n" + prefix
                }
                replaceMultiple(ranges, with: values)
            }
            override func insertTab(_ sender: Any?) {
                guard ranges.count > 1, !hasMarkedText() else { super.insertTab(sender); return }
                replaceMultiple(ranges, with: Array(repeating: String(repeating: " ", count: indentationWidth), count: ranges.count))
            }
            override func paste(_ sender: Any?) {
                guard ranges.count > 1, !hasMarkedText(), let text = NSPasteboard.general.string(forType: .string) else { super.paste(sender); return }
                insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            override func deleteBackward(_ sender: Any?) {
                guard ranges.count > 1, !hasMarkedText() else { super.deleteBackward(sender); return }
                deleteMultiple(backward: true)
            }
            override func deleteForward(_ sender: Any?) {
                guard ranges.count > 1, !hasMarkedText() else { super.deleteForward(sender); return }
                deleteMultiple(backward: false)
            }
            private func deleteMultiple(backward: Bool) {
                let source = string as NSString
                var edits: [NSRange] = []
                for range in ranges {
                    let edit: NSRange
                    if range.length > 0 { edit = range }
                    else if backward && range.location > 0 { edit = source.rangeOfComposedCharacterSequence(at: range.location - 1) }
                    else if !backward && range.location < source.length { edit = source.rangeOfComposedCharacterSequence(at: range.location) }
                    else { edit = range }
                    if let last = edits.last, NSMaxRange(last) >= edit.location {
                        edits[edits.count - 1] = NSUnionRange(last, edit)
                    } else { edits.append(edit) }
                }
                replaceMultiple(edits, with: Array(repeating: "", count: edits.count))
            }
            override func draw(_ dirtyRect: NSRect) {
                super.draw(dirtyRect)
                guard ranges.count > 1, let layoutManager, textContainer != nil else { return }
                insertionPointColor.setFill()
                for range in ranges where range.length == 0 {
                    var rect: NSRect
                    if range.location >= (string as NSString).length { rect = layoutManager.extraLineFragmentRect }
                    else {
                        let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                        rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                        rect.origin.x += layoutManager.location(forGlyphAt: glyph).x
                    }
                    rect.origin.x += textContainerOrigin.x
                    rect.origin.y += textContainerOrigin.y
                    rect.size.width = 1
                    if rect.height == 0 { rect.size.height = font?.pointSize ?? 14 }
                    rect.fill()
                }
            }
            var indentationWidth = 4
            var language = SourceLanguage.swift

            @objc func indentCode(_ sender: Any?) { transformLines(.indent) }
            @objc func outdentCode(_ sender: Any?) { transformLines(.outdent) }
            @objc func toggleCodeComment(_ sender: Any?) { transformLines(.comment) }

            private func transformLines(_ action: LineEditing.Action) {
                guard !hasMarkedText() else { return }
                if action == .comment, language.commentPrefix == nil { NSSound.beep(); return }
                let source = string as NSString
                let selection = selectedRange()
                let range = source.lineRange(for: selection)
                let replacement = LineEditing.transform(source.substring(with: range), action: action, width: indentationWidth, comment: language.commentPrefix)
                guard shouldChangeText(in: range, replacementString: replacement) else { return }
                textStorage?.replaceCharacters(in: range, with: replacement)
                didChangeText()
                setSelectedRange(NSRange(location: range.location, length: (replacement as NSString).length))
            }
        }

        enum LineEditing {
            enum Action { case indent, outdent, comment }
            static func transform(_ source: String, action: Action, width: Int, comment: String?) -> String {
                var lines = source.components(separatedBy: "\n")
                let trailingNewline = source.hasSuffix("\n")
                if trailingNewline { lines.removeLast() }
                let marker = comment ?? ""
                let nonempty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let uncomment = !nonempty.isEmpty && nonempty.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }
                lines = lines.map { line in
                    switch action {
                    case .indent: return String(repeating: " ", count: width) + line
                    case .outdent:
                        if line.hasPrefix("\t") { return String(line.dropFirst()) }
                        return String(line.dropFirst(line.prefix(width).prefix { $0 == " " }.count))
                    case .comment:
                        guard !marker.isEmpty, !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
                        let prefix = String(line.prefix { $0 == " " || $0 == "\t" })
                        let text = String(line.dropFirst(prefix.count))
                        if uncomment {
                            var remainder = String(text.dropFirst(marker.count))
                            if remainder.hasPrefix(" ") { remainder.removeFirst() }
                            return prefix + remainder
                        }
                        return prefix + marker + " " + text
                    }
                }
                return lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
            }
        }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var dark = false
        var documentID: UUID?
        var reloadVersion = 0
        var revealID: UUID?
        weak var view: NSTextView?
        var changed: (String) -> Void
        var theme: EditorTheme?
        var foreground = NSColor.textColor
        var language = SourceLanguage.swift
        var tabWidth = 4
        var isActive = true
        var caretLine: ((Int) -> Void)?
        var caretPosition: ((Int, Int) -> Void)?
        private var lastCaretLine = 0
        private var work: Task<Void, Never>?
        init(changed: @escaping (String) -> Void) { self.changed = changed }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard isActive, let view, let scroll = view.enclosingScrollView as? CodeScrollView else { return }
            reportPosition()
            let selection = view.selectedRange()
            guard let caretLine else { return }
            guard selection.length == 0, selection.location <= (view.string as NSString).length else { return }
            let line = scroll.outline.line(at: selection.location) + 1
            guard line != lastCaretLine else { return }
            lastCaretLine = line
            caretLine(line)
        }
        /// Line from the outline's index, which textDidChange refreshes and then re-reports.
        private func reportPosition() {
            guard let caretPosition, let view, let scroll = view.enclosingScrollView as? CodeScrollView else { return }
            let location = view.selectedRange().location, source = view.string as NSString
            guard location <= source.length else { return }
            let start = source.lineRange(for: NSRange(location: location, length: 0)).location
            caretPosition(scroll.outline.line(at: location) + 1, location - start + 1)
        }
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if selector == #selector(NSResponder.insertTab(_:)), textView.selectedRange().length == 0 {
                textView.insertText(String(repeating: " ", count: tabWidth), replacementRange: textView.selectedRange())
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)), textView.selectedRange().length == 0 {
                let source = textView.string as NSString
                let selection = textView.selectedRange()
                let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
                let prefix = source.substring(with: NSRange(location: line.location, length: selection.location - line.location))
                let indentation = String(prefix.prefix { $0 == " " || $0 == "\t" })
                textView.insertText("\n" + indentation, replacementRange: selection)
                return true
            }
            return false
        }
        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            (view.enclosingScrollView as? CodeScrollView)?.updateNavigation(source: view.string, tokens: [], language: nil)
            if isActive { reportPosition() }
            // `view.string` is a bridged NSString. SwiftUI compares the document text on every
            // update, and comparing bridged strings walks them a character at a time.
            var text = view.string
            text.makeContiguousUTF8()
            changed(text)
            work?.cancel()
            work = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                self?.highlight()
            }
        }
        func highlight() {
            guard let view, !view.hasMarkedText(), let storage = view.textStorage else { return }
            var tokens: [SyntaxToken] = []
            do { tokens = try SyntaxHighlighter.tokens(in: view.string, language: language) }
            catch { assertionFailure("Invalid built-in highlight expression: \(error)") }
            defer { (view.enclosingScrollView as? CodeScrollView)?.updateNavigation(source: view.string, tokens: tokens, language: language) }
            let palette = theme ?? ThemeStore.shared.theme(named: "System")
            var colors: [SyntaxToken.Kind: NSColor] = [:]
            // Writing an attribute re-lays out its range, so only runs whose colour changes are
            // written. An edit then costs its own line, not the whole document.
            func paint(_ color: NSColor, _ range: NSRange) {
                guard range.length > 0 else { return }
                var run = NSRange()
                if storage.attribute(.foregroundColor, at: range.location, longestEffectiveRange: &run, in: range) as? NSColor == color,
                   run == range { return }
                storage.addAttribute(.foregroundColor, value: color, range: range)
            }
            storage.beginEditing()
            var cursor = 0
            // One ordered pass: text between tokens takes the theme colour, so keywords inside
            // comments/strings are never recoloured.
            for token in tokens {
                paint(foreground, NSRange(location: cursor, length: token.range.location - cursor))
                let color = colors[token.kind] ?? palette.color(for: token.kind, dark: dark)
                colors[token.kind] = color
                paint(color, token.range)
                cursor = max(cursor, NSMaxRange(token.range))
            }
            paint(foreground, NSRange(location: cursor, length: storage.length - cursor))
            storage.endEditing()
        }
    }
}
