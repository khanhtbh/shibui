import AppKit
import SwiftUI

/// What a new window should open. `id` makes every seed distinct, so `openWindow(value:)` always
/// creates a window instead of focusing an existing one.
struct WindowSeed: Codable, Hashable {
    var id = UUID()
    var folder: URL?
    var file: URL?
}

private struct WorkspaceFocusKey: FocusedValueKey { typealias Value = Workspace }

extension FocusedValues {
    /// The workspace of the focused window; menu commands act on it.
    var workspace: Workspace? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
}

/// Weak registry of every open window's workspace, for quitting and for "focus the window that
/// already has this file/folder" instead of opening a second, conflicting editor.
@MainActor final class WorkspaceRegistry {
    static let shared = WorkspaceRegistry()
    private struct Box { weak var workspace: Workspace? }
    private var boxes: [Box] = []

    var all: [Workspace] { boxes.compactMap(\.workspace) }

    func add(_ workspace: Workspace) {
        boxes.removeAll { $0.workspace == nil }
        if !all.contains(where: { $0 === workspace }) { boxes.append(Box(workspace: workspace)) }
    }

    /// Returns whether the workspace was registered.
    @discardableResult func remove(_ workspace: Workspace) -> Bool {
        let had = all.contains { $0 === workspace }
        boxes.removeAll { $0.workspace == nil || $0.workspace === workspace }
        return had
    }

    static func normalized(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    func workspace(openingFolder url: URL, excluding other: Workspace? = nil) -> Workspace? {
        let path = Self.normalized(url)
        return all.first { $0 !== other && $0.folderURL.map(Self.normalized) == path }
    }

    func holder(of file: URL, excluding other: Workspace?) -> (workspace: Workspace, document: EditorDocument)? {
        let path = Self.normalized(file)
        for workspace in all where workspace !== other {
            if let document = workspace.documents.first(where: { $0.fileURL.map(Self.normalized) == path }) {
                return (workspace, document)
            }
        }
        return nil
    }
}

@MainActor func chooseFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    return panel.runModal() == .OK ? panel.url : nil
}

/// Opening recents: reuse the focused window only when it is empty, otherwise open a new one,
/// and never open the same folder twice.
@MainActor enum RecentActions {
    static func openFolder(_ url: URL, in workspace: Workspace?, openWindow: OpenWindowAction) {
        if let existing = WorkspaceRegistry.shared.workspace(openingFolder: url) { existing.focusWindow(); return }
        if let workspace, workspace.folderURL == nil, workspace.tabs.isEmpty {
            workspace.openFolder(at: url)
        } else {
            openWindow(value: WindowSeed(folder: url))
        }
    }

    static func openFolderInNewWindow(_ url: URL, openWindow: OpenWindowAction) {
        if let existing = WorkspaceRegistry.shared.workspace(openingFolder: url) { existing.focusWindow(); return }
        openWindow(value: WindowSeed(folder: url))
    }

    static func openFile(_ url: URL, in workspace: Workspace?, openWindow: OpenWindowAction) {
        if let workspace { workspace.load(url) } else { openWindow(value: WindowSeed(file: url)) }
    }
}

/// One window's content: owns its own workspace (folder, documents, terminals, git state).
struct WorkspaceWindow: View {
    let seed: WindowSeed?
    @State private var workspace = Workspace()
    @State private var seeded = false

    var body: some View {
        WorkspaceView(workspace: workspace)
            .focusedSceneValue(\.workspace, workspace)
            .navigationTitle(workspace.windowTitle)
            .onAppear {
                workspace.recordsRecents = true
                workspace.navigatorVisible = UserDefaults.standard.object(forKey: Workspace.navigatorVisibilityKey) as? Bool ?? true
                workspace.sidebarWidth = min(300, max(200, (UserDefaults.standard.object(forKey: Workspace.sidebarWidthKey) as? NSNumber).map { CGFloat(truncating: $0) } ?? Workspace.defaultSidebarWidth))
                workspace.editorFraction = min(0.75, max(0.25, (UserDefaults.standard.object(forKey: Workspace.editorFractionKey) as? NSNumber).map { CGFloat(truncating: $0) } ?? Workspace.defaultEditorFraction))
                WorkspaceRegistry.shared.add(workspace)
                guard !seeded else { return }
                seeded = true
                if let folder = seed?.folder { workspace.openFolder(at: folder) }
                else if let file = seed?.file { workspace.load(file) }
                else {
                    switch StartupContent(rawValue: UserDefaults.standard.string(forKey: "startup.content") ?? StartupContent.welcome.rawValue) ?? .welcome {
                    case .welcome: break
                    case .untitled: workspace.newDocument()
                    case .terminal: workspace.openTerminal()
                    }
                }
            }
    }
}

/// Menu bar commands. They act on the focused window's workspace and are disabled when no
/// document window is focused (Settings, or no window open).
struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) private var workspace
    @Environment(\.openWindow) private var openWindow
    private let recents = RecentStore.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New File") { workspace?.newDocument() }.keyboardShortcut("n", modifiers: [.command]).disabled(workspace == nil)
            Button("New Window") { openWindow(value: WindowSeed()) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Open File...") { workspace?.openFile() }.keyboardShortcut("o", modifiers: [.command]).disabled(workspace == nil)
            Button("Open Folder...") { workspace?.openFolder() }
                .keyboardShortcut("o", modifiers: [.command, .option]).disabled(workspace == nil)
            Button("Open Folder in New Window...") {
                if let url = chooseFolder() { RecentActions.openFolderInNewWindow(url, openWindow: openWindow) }
            }.keyboardShortcut("o", modifiers: [.command, .option, .shift])
            Menu("Open Recent") {
                if !recents.folders.isEmpty {
                    Section("Folders") {
                        ForEach(recents.folders, id: \.self) { url in
                            Button(url.lastPathComponent) { RecentActions.openFolder(url, in: workspace, openWindow: openWindow) }
                                .help(url.path)
                        }
                    }
                }
                if !recents.files.isEmpty {
                    Section("Files") {
                        ForEach(recents.files, id: \.self) { url in
                            Button(url.lastPathComponent) { RecentActions.openFile(url, in: workspace, openWindow: openWindow) }
                                .help(url.path)
                        }
                    }
                }
                Divider()
                Button("Clear Menu") { recents.clear(.file); recents.clear(.folder) }
            }.disabled(recents.files.isEmpty && recents.folders.isEmpty)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { workspace?.save() }.keyboardShortcut("s")
                .disabled(workspace?.cardCovered == true || workspace?.currentDocument == nil)
        }
        CommandGroup(replacing: .windowArrangement) {
            Button(workspace?.currentTab == nil ? "Close Window" : "Close Tab") {
                if let workspace, let tab = workspace.currentTab { workspace.close(tab) }
                else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w").disabled(workspace == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("Quick Open…") { workspace?.quickOpenVisible = true }.keyboardShortcut("p").disabled(workspace == nil)
            Button("Find in Workspace…") { workspace?.searchVisible.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(workspace == nil)
            Button("New Terminal Tab") {
                if let workspace { workspace.openTerminal() }
            }.keyboardShortcut("`", modifiers: [.control, .shift]).disabled(workspace == nil)
            Button("Split Terminal Right") {
                if let workspace, let tab = workspace.terminals.selectedTab { workspace.terminals.split(tab, direction: .right) }
            }.keyboardShortcut("d", modifiers: [.command]).disabled(workspace?.terminals.selectedTab == nil)
            Menu("Split Terminal") {
                ForEach(SplitDirection.allCases) { direction in
                    Button(direction.label) {
                        if let workspace, let tab = workspace.terminals.selectedTab { workspace.terminals.split(tab, direction: direction) }
                    }
                }
            }.disabled(workspace?.terminals.selectedTab == nil)
            Button(workspace?.visible == true ? "Hide Preview" : "Show Preview") { workspace?.visible.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(workspace?.cardCovered == true || workspace?.previewOnly == true || workspace?.documentPreview != true)
            Button("Preview in New Tab") {
                if let workspace, let document = workspace.currentDocument { workspace.openPreviewTab(document) }
            }.disabled(workspace?.cardCovered == true || workspace?.previewOnly == true || workspace?.documentPreview != true)
            Button("Show Changes") { workspace?.openChanges() }
                .keyboardShortcut("g", modifiers: [.control, .shift]).disabled(workspace == nil)
            Button(workspace?.navigatorVisible == false ? "Show Project Navigator" : "Hide Project Navigator") {
                workspace?.navigatorVisible.toggle()
            }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(workspace == nil)
            Button("Reset Pane Layout") { workspace?.resetLayout() }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(workspace == nil)
        }
        CommandGroup(after: .textEditing) {
            Group {
                Button("Go to Line…") { workspace?.goToLineVisible = true }.keyboardShortcut("l", modifiers: [.command])
                Button("Add Next Occurrence") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.addNextOccurrence(_:)), to: nil, from: nil) }.keyboardShortcut("d", modifiers: [.command, .option])
                Button("Add Caret Above") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.addCaretAbove(_:)), to: nil, from: nil) }.keyboardShortcut(.upArrow, modifiers: [.control, .shift])
                Button("Add Caret Below") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.addCaretBelow(_:)), to: nil, from: nil) }.keyboardShortcut(.downArrow, modifiers: [.control, .shift])
                Button("Indent") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.indentCode(_:)), to: nil, from: nil) }.keyboardShortcut("]")
                Button("Outdent") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.outdentCode(_:)), to: nil, from: nil) }.keyboardShortcut("[")
                Button("Toggle Line Comment") { NSApp.sendAction(#selector(SwiftEditor.CodeTextView.toggleCodeComment(_:)), to: nil, from: nil) }.keyboardShortcut("/")
                Button("Find...") { NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: findItem(.showFindInterface)) }.keyboardShortcut("f")
                Button("Find and Replace...") { NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: findItem(.showReplaceInterface)) }.keyboardShortcut("f", modifiers: [.command, .option])
            }.disabled(workspace?.cardCovered == true || workspace?.currentDocument?.isEditable != true || workspace?.previewOnly == true)
        }
    }

    private func findItem(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem()
        item.tag = action.rawValue
        return item
    }
}

/// Up to four recent folders and files, for the empty editor and the empty navigator.
struct WelcomeView: View {
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow
    private let store = RecentStore.shared

    private struct Action: Identifiable {
        let id: String
        let icon: String
        let title: String
        let keys: [String]
        let run: () -> Void
    }

    private var hasFolder: Bool { workspace.folderURL != nil }

    /// Starting a project vs. getting around inside one: the actions follow what is actually open.
    private var actions: [Action] {
        if hasFolder {
            return [
                Action(id: "quick", icon: "magnifyingglass", title: "Go to File", keys: ["⌘", "P"]) { workspace.quickOpenVisible = true },
                Action(id: "search", icon: "text.magnifyingglass", title: "Search in Folder", keys: ["⌘", "⇧", "F"]) { workspace.searchVisible = true },
                Action(id: "new", icon: "square.and.pencil", title: "New File", keys: ["⌘", "N"]) { workspace.newDocument() }
            ]
        }
        return [
            Action(id: "folder", icon: "folder", title: "Open Folder", keys: ["⌘", "⌥", "O"]) { workspace.openFolder() },
            Action(id: "file", icon: "doc", title: "Open File", keys: ["⌘", "O"]) { workspace.openFile() },
            Action(id: "new", icon: "square.and.pencil", title: "New File", keys: ["⌘", "N"]) { workspace.newDocument() }
        ]
    }

    /// Five lines at most. With a folder open only files make sense; otherwise up to three
    /// folders first, and files fill what is left.
    private var recents: [(url: URL, isFolder: Bool)] {
        let limit = 5
        guard !hasFolder else { return store.files.prefix(limit).map { (url: $0, isFolder: false) } }
        let folders = store.folders.prefix(3).map { (url: $0, isFolder: true) }
        let files = store.files.prefix(limit - folders.count).map { (url: $0, isFolder: false) }
        return folders + files
    }

    var body: some View {
        VStack(spacing: 30) {
            header
            VStack(spacing: 2) {
                ForEach(actions) { action in WelcomeRow(icon: action.icon, title: action.title, keys: action.keys, action: action.run) }
            }
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("RECENT").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 10).padding(.bottom, 4)
                    ForEach(recents, id: \.url) { item in
                        WelcomeRow(icon: nil, title: item.url.lastPathComponent, detail: Self.location(item.url), leading: AnyView(
                            item.isFolder ? AnyView(LucideIcon(symbol: .folder)) : AnyView(FileTypeIcon(url: item.url))
                        )) {
                            if item.isFolder { RecentActions.openFolder(item.url, in: workspace, openWindow: openWindow) }
                            else { workspace.load(item.url) }
                        }
                        .help(item.url.path)
                    }
                }
            }
        }
        .frame(width: 340)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome")
    }

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.tint.opacity(0.14))
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.tint.opacity(0.25), lineWidth: 1)
                Image(systemName: hasFolder ? "folder" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(.tint)
            }
            .frame(width: 60, height: 60).accessibilityHidden(true)
            VStack(spacing: 5) {
                Text(hasFolder ? workspace.projectName : "Shibui").font(.system(size: 20, weight: .semibold)).lineLimit(1)
                if let branch = workspace.git.branchLabel, hasFolder {
                    Label(branch, systemImage: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text(hasFolder ? "Pick a file to start." : "Read and edit code, quietly.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Where a recent item lives, with the home folder abbreviated.
    private static func location(_ url: URL) -> String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }
}

/// One tappable line: icon, title, optional location, and shortcut keycaps on the right.
private struct WelcomeRow: View {
    var icon: String?
    let title: String
    var detail: String?
    var keys: [String] = []
    var leading: AnyView?
    let action: () -> Void
    @State private var hovering = false

    init(icon: String?, title: String, detail: String? = nil, keys: [String] = [], leading: AnyView? = nil, action: @escaping () -> Void) {
        self.icon = icon; self.title = title; self.detail = detail; self.keys = keys; self.leading = leading; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let leading { leading } else if let icon { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.secondary) }
                }.frame(width: 18)
                Text(title).font(.system(size: 13)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 8)
                if !keys.isEmpty { Keycaps(keys: keys) }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .modifier(ShellFill(level: .hover, kind: .roundedRect(8), visible: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(keys.isEmpty ? "" : "Shortcut \(keys.joined())")
    }
}

private struct Keycaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }.accessibilityHidden(true)
    }
}
