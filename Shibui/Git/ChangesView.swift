import AppKit
import SwiftUI

/// The Changes tab: every file git reports as changed on the left, its diff against HEAD on the
/// right. Read-only; files open in their own editor tab from here.
struct ChangesView: View {
    let workspace: Workspace
    @State private var selected: URL?
    @State private var rows: [Git.DiffLine] = []
    @State private var message: String?
    @State private var listWidth: CGFloat = 260
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("editor.font") private var font = "System Monospaced"
    @AppStorage("editor.size") private var size = 14.0
    @Environment(\.colorScheme) private var colorScheme

    private var git: GitModel { workspace.git }
    private var changes: [(url: URL, state: Git.FileState)] { git.changedFiles }

    var body: some View {
        HStack(spacing: 0) {
            fileList.frame(width: listWidth)
            ResizeCursorRegion(axis: .horizontal, adjust: { delta in listWidth = min(480, max(180, listWidth + delta)) })
                .frame(width: 6).background { HStack { Divider() } }
                .accessibilityLabel("Changed files width")
            diffPane.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if selected == nil { selected = changes.first?.url } }
        .onChange(of: changes.map(\.url)) { _, urls in
            if let selected, urls.contains(selected) { return }
            selected = urls.first
        }
        // Reload the diff when the selection changes or git state moves (a commit, a save).
        .task(id: DiffKey(url: selected, version: git.statusVersion)) { await load() }
    }

    private struct DiffKey: Equatable { let url: URL?; let version: Int }

    private func load() async {
        guard let selected else { rows = []; message = nil; return }
        do {
            let loaded = try await git.diff(for: selected)
            guard !Task.isCancelled else { return }
            rows = loaded
            message = loaded.isEmpty ? "No differences against HEAD." : nil
        } catch {
            guard !Task.isCancelled else { return }
            rows = []
            message = (error as? Git.Failure)?.message ?? error.localizedDescription
        }
    }

    private func relativeFolder(_ url: URL) -> String {
        guard let root = git.snapshot?.root else { return "" }
        return (Git.relativePath(url, root: root) as NSString).deletingLastPathComponent
    }

    // MARK: File list

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("CHANGES").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(changes.count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(.horizontal, 12).frame(height: 32)
            Divider()
            if git.unavailable {
                placeholder("Not a git repository", "Open a folder inside a git repository to track changes.")
            } else if changes.isEmpty {
                placeholder("No changes", "The working tree matches HEAD.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(changes, id: \.url) { change in row(change) }
                    }.padding(6)
                }
            }
        }
    }

    private func row(_ change: (url: URL, state: Git.FileState)) -> some View {
        Button { selected = change.url } label: {
            HStack(spacing: 7) {
                FileTypeIcon(url: change.url)
                VStack(alignment: .leading, spacing: 1) {
                    Text(change.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    let folder = relativeFolder(change.url)
                    if !folder.isEmpty {
                        Text(folder).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
                GitBadge(state: change.state)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6).frame(minHeight: 30)
            .modifier(ShellFill(level: .selected, visible: change.url == selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(change.url.path)
        .accessibilityAddTraits(change.url == selected ? .isSelected : [])
        .contextMenu {
            Button("Open in New Tab", systemImage: "arrow.up.forward.square") { workspace.load(change.url) }
                .disabled(change.state == .deleted)
            Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([change.url]) }
                .disabled(change.state == .deleted)
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(change.url.path, forType: .string) }
        }
    }

    private func placeholder(_ title: String, _ detail: String) -> some View {
        ContentUnavailableView(title, systemImage: "arrow.triangle.branch", description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Diff

    private var diffPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let selected {
                    Text(selected.lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(relativeFolder(selected)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button { workspace.load(selected) } label: { Label("Open in New Tab", systemImage: "arrow.up.forward.square") }
                        .buttonStyle(.borderless).controlSize(.small)
                        .disabled(git.state(of: selected) == .deleted)
                        .help("Open this file in an editor tab")
                } else { Spacer() }
            }.padding(.horizontal, 12).frame(height: 32)
            Divider()
            if let message {
                ContentUnavailableView(message, systemImage: "doc.text").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selected == nil {
                ContentUnavailableView("Select a file", systemImage: "sidebar.left").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiffTextView(rows: rows, language: SourceLanguage.detect(selected), theme: ThemeStore.shared.theme(named: theme),
                             dark: colorScheme == .dark, font: resolvedFont) { line in
                    if let selected, git.state(of: selected) != .deleted { workspace.open(selected, line: line) }
                }
            }
        }
    }

    private var resolvedFont: NSFont {
        let pointSize = min(32, max(10, size - 1))
        return (font == "System Monospaced" ? nil : NSFont(name: font, size: pointSize)) ?? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }
}

/// Read-only, selectable diff text: old/new line numbers, +/− marker, tinted rows and the
/// file's syntax colors. Double-clicking a line opens the file at that line.
struct DiffTextView: NSViewRepresentable {
    let rows: [Git.DiffLine]
    let language: SourceLanguage
    let theme: EditorTheme
    let dark: Bool
    let font: NSFont
    let openLine: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.textContainerInset = NSSize(width: 0, height: 6)
        text.textContainer?.lineFragmentPadding = 0
        // No wrapping: diff columns stay aligned.
        text.isHorizontallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel("Diff")
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleClicked(_:)))
        click.numberOfClicksRequired = 2
        click.delaysPrimaryMouseButtonEvents = false
        text.addGestureRecognizer(click)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let text = scroll.documentView as! NSTextView
        context.coordinator.openLine = openLine
        let key = Coordinator.Key(rows: rows, language: language.rawValue, theme: theme, dark: dark, font: font)
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        let palette = theme.palette(dark: dark)
        text.backgroundColor = ThemePalette.color(palette.editor)
        let (content, targets) = Self.render(rows, language: language, theme: theme, dark: dark, font: font)
        context.coordinator.targets = targets
        text.textStorage?.setAttributedString(content)
        text.scroll(.zero)
    }

    /// Builds the attributed diff and, per row, the working-tree line it opens (nil for none).
    static func render(_ rows: [Git.DiffLine], language: SourceLanguage, theme: EditorTheme, dark: Bool,
                       font: NSFont) -> (NSAttributedString, [Int?]) {
        let palette = theme.palette(dark: dark)
        let text = ThemePalette.color(palette.text)
        let muted = text.withAlphaComponent(0.45)
        let width = String(rows.compactMap { max($0.old ?? 0, $0.new ?? 0) }.max() ?? 0).count
        func number(_ value: Int?) -> String {
            let digits = value.map(String.init) ?? ""
            return String(repeating: " ", count: max(0, width - digits.count)) + digits
        }
        let out = NSMutableAttributedString()
        var targets: [Int?] = []
        var lastNew = 1
        for row in rows {
            let start = out.length
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: text]
            switch row.kind {
            case .hunk:
                out.append(NSAttributedString(string: row.text + "\n", attributes: [.font: font, .foregroundColor: muted]))
                out.addAttribute(.backgroundColor, value: ThemePalette.color(palette.accent).withAlphaComponent(0.10),
                                 range: NSRange(location: start, length: out.length - start))
                targets.append(row.new)
                if let new = row.new { lastNew = new }
                continue
            case .note:
                out.append(NSAttributedString(string: "  " + row.text + "\n", attributes: [.font: font, .foregroundColor: muted]))
                targets.append(nil)
                continue
            default: break
            }
            let marker = row.kind == .added ? "+" : row.kind == .removed ? "−" : " "
            let gutter = "\(number(row.old)) \(number(row.new)) \(marker) "
            out.append(NSAttributedString(string: gutter, attributes: [.font: font, .foregroundColor: muted]))
            let codeStart = out.length
            out.append(NSAttributedString(string: row.text, attributes: base))
            if let tokens = try? SyntaxHighlighter.tokens(in: row.text, language: language) {
                for token in tokens where NSMaxRange(token.range) <= (row.text as NSString).length {
                    out.addAttribute(.foregroundColor, value: theme.color(for: token.kind, dark: dark),
                                     range: NSRange(location: codeStart + token.range.location, length: token.range.length))
                }
            }
            out.append(NSAttributedString(string: "\n", attributes: base))
            let tint: NSColor? = row.kind == .added ? Git.Color.added : row.kind == .removed ? Git.Color.removed : nil
            if let tint {
                out.addAttribute(.backgroundColor, value: tint.withAlphaComponent(dark ? 0.18 : 0.13),
                                 range: NSRange(location: start, length: out.length - start))
            }
            if let new = row.new { lastNew = new }
            // A removed line opens where it used to be: the next line of the working tree.
            targets.append(row.new ?? lastNew)
        }
        // ponytail: per-line highlighting can't see multi-line strings/comments; colors may be off inside them. Highlight whole old/new texts if that matters.
        return (out, targets)
    }

    @MainActor final class Coordinator: NSObject {
        struct Key: Equatable { let rows: [Git.DiffLine]; let language: String; let theme: EditorTheme; let dark: Bool; let font: NSFont }
        var key: Key?
        var targets: [Int?] = []
        var openLine: ((Int) -> Void)?

        @objc func doubleClicked(_ recognizer: NSClickGestureRecognizer) {
            guard let text = recognizer.view as? NSTextView, let layout = text.layoutManager, let container = text.textContainer else { return }
            var point = recognizer.location(in: text)
            point.x -= text.textContainerOrigin.x; point.y -= text.textContainerOrigin.y
            let glyph = layout.glyphIndex(for: point, in: container)
            let character = layout.characterIndexForGlyph(at: glyph)
            // Row index = newlines before the clicked character (each row ends with one).
            let row = text.string.utf16.prefix(character).reduce(0) { $1 == 10 ? $0 + 1 : $0 }
            guard targets.indices.contains(row), let line = targets[row] else { return }
            openLine?(line)
        }
    }
}
