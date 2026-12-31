import AppKit
import SwiftUI

/// What a new window should open. `id` makes every seed distinct, so `openWindow(value:)` always
/// creates a window instead of focusing an existing one.
struct WindowSeed: Codable, Hashable {
    var id = UUID()
    var folder: URL?
    var file: URL?
}

/// What each window had open at quit: folder, files with their carets, and terminal folders.
/// Shells are not restarted with their old processes or scrollback; new shells open in the saved folders.
struct SessionSnapshot: Codable, Equatable {
    var folder: URL?
    struct File: Codable, Equatable { var url: URL; var line = 1, column = 1 }
    var files: [File] = []
    var selected: URL?
    var terminals: [URL] = []

    static let key = "session.windows"

    @MainActor init(_ workspace: Workspace) {
        folder = workspace.folderURL
        files = workspace.documents.compactMap { document in
            document.fileURL.map { File(url: $0, line: document.caret.line, column: document.caret.column) }
        }
        selected = workspace.currentDocument?.fileURL
        terminals = workspace.terminals.tabs.map { $0.focusedSession.linkBase }
    }

    /// Saves only real windows; an empty list (last window already closed) keeps the previous session.
    @MainActor static func save(_ workspaces: [Workspace], to defaults: UserDefaults = .standard) {
        let windows = workspaces.filter(\.recordsRecents).map(SessionSnapshot.init)
        guard !windows.isEmpty, let data = try? JSONEncoder().encode(windows) else { return }
        defaults.set(data, forKey: key)
    }

    static func load(from defaults: UserDefaults = .standard) -> [SessionSnapshot] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([SessionSnapshot].self, from: $0) } ?? []
    }

    /// Reopens what still exists; missing files and folders are skipped silently.
    @MainActor func apply(to workspace: Workspace) {
        let fm = FileManager.default
        if let folder, fm.fileExists(atPath: folder.path) { workspace.openFolder(at: folder) }
        for file in files where fm.fileExists(atPath: file.url.path) {
            workspace.load(file.url)
            let url = file.url.resolvingSymlinksInPath().standardizedFileURL
            workspace.documents.first { $0.fileURL == url }?.initialReveal = EditorReveal(line: file.line, column: file.column, id: UUID())
        }
        for directory in terminals { workspace.openTerminal(at: fm.fileExists(atPath: directory.path) ? directory : nil) }
        if let selected, let document = workspace.documents.first(where: { $0.fileURL == selected.resolvingSymlinksInPath().standardizedFileURL }) {
            workspace.select(document)
        }
    }
}

private struct WorkspaceFocusKey: FocusedValueKey { typealias Value = Workspace }
private struct WorkspaceHostFocusKey: FocusedValueKey { typealias Value = WorkspaceHost }

extension FocusedValues {
    /// The workspace of the focused window; menu commands act on it.
    var workspace: Workspace? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
    var workspaceHost: WorkspaceHost? {
        get { self[WorkspaceHostFocusKey.self] }
        set { self[WorkspaceHostFocusKey.self] = newValue }
    }
}

/// Every workspace in one window. All stay mounted (terminals keep running, editors keep undo and
/// scroll); only `active` is shown. Workspace.focusWindow() routes here, so "this folder is already
/// open" switches workspace instead of opening a window.
@MainActor @Observable final class WorkspaceHost {
    private(set) var all: [Workspace] = []
    private(set) var active: Workspace
    /// Set once the window appears; until then nothing is registered or written to UserDefaults.
    private(set) var attached = false
    @ObservationIgnored weak var window: NSWindow? { didSet { for workspace in all { workspace.window = window } } }

    init() {
        active = Workspace()
        adopt(active)
    }

    func attach() {
        guard !attached else { return }
        attached = true
        for workspace in all { workspace.recordsRecents = true; WorkspaceRegistry.shared.add(workspace) }
    }

    private func adopt(_ workspace: Workspace) {
        let defaults = UserDefaults.standard
        workspace.navigatorVisible = defaults.object(forKey: Workspace.navigatorVisibilityKey) as? Bool ?? true
        workspace.sidebarWidth = min(300, max(200, (defaults.object(forKey: Workspace.sidebarWidthKey) as? NSNumber).map { CGFloat(truncating: $0) } ?? Workspace.defaultSidebarWidth))
        workspace.editorFraction = min(0.75, max(0.25, (defaults.object(forKey: Workspace.editorFractionKey) as? NSNumber).map { CGFloat(truncating: $0) } ?? Workspace.defaultEditorFraction))
        workspace.host = self
        workspace.window = window
        workspace.recordsRecents = attached
        if attached { WorkspaceRegistry.shared.add(workspace) }
        all.append(workspace)
    }

    /// A new, empty workspace at the end of the list; not activated.
    @discardableResult func add() -> Workspace {
        let workspace = Workspace()
        adopt(workspace)
        return workspace
    }

    func activate(_ workspace: Workspace) {
        guard all.contains(where: { $0 === workspace }) else { return }
        if workspace !== active {
            // Keys must not keep going to a hidden workspace's terminal or editor.
            window?.makeFirstResponder(nil)
            active = workspace
            if workspace.terminals.visible, let terminal = workspace.terminals.selectedTab { workspace.select(terminal) }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// ⌃⌘] / ⌃⌘[: cycle through this window's workspaces.
    func cycle(_ step: Int) {
        guard let index = all.firstIndex(where: { $0 === active }) else { return }
        activate(all[(index + step + all.count) % all.count])
    }

    /// Opens a folder as a workspace in this window: focuses it if already open anywhere, reuses the
    /// active workspace when it is empty, else adds one. Terminal-first startup also starts a shell there.
    func open(_ folder: URL) {
        if let existing = WorkspaceRegistry.shared.workspace(openingFolder: folder) { existing.focusWindow(); return }
        let target = active.folderURL == nil && active.tabs.isEmpty ? active : add()
        target.openFolder(at: folder)
        activate(target)
        if UserDefaults.standard.string(forKey: "startup.content") == StartupContent.terminal.rawValue, target.terminals.tabs.isEmpty {
            target.openTerminal(at: folder)
        }
    }

    /// Asks about its unsaved files and running terminals first; the window always keeps one workspace.
    func close(_ workspace: Workspace) async {
        guard all.contains(where: { $0 === workspace }) else { return }
        activate(workspace)
        guard workspace.confirmAllDocuments(), workspace.terminals.confirmStop(), await workspace.terminals.closeAll() else { return }
        let index = all.firstIndex { $0 === workspace } ?? 0
        if all.count == 1 { add() }
        all.removeAll { $0 === workspace }
        if active === workspace { activate(all[min(index, all.count - 1)]) }
        WorkspaceRegistry.shared.remove(workspace)
        await workspace.shutdown()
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
        if let host = workspace?.host { host.open(url); return }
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
    /// The session is restored once per launch, by the first window.
    @MainActor private static var restored = false
    @State private var host = WorkspaceHost()
    @State private var seeded = false

    var body: some View {
        ZStack {
            ForEach(host.all, id: \.hostID) { workspace in
                let shown = workspace === host.active
                WorkspaceView(workspace: workspace)
                    .opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
            }
        }
        .background(TerminalWindowGuard(host: host))
        .focusedSceneValue(\.workspace, host.active)
        .focusedSceneValue(\.workspaceHost, host)
        .navigationTitle(host.active.windowTitle)
        .onAppear {
            host.attach()
            guard !seeded else { return }
            seeded = true
            let workspace = host.active
            if let folder = seed?.folder { workspace.openFolder(at: folder) }
            else if let file = seed?.file { workspace.load(file) }
            else {
                switch StartupContent(rawValue: UserDefaults.standard.string(forKey: "startup.content") ?? StartupContent.welcome.rawValue) ?? .welcome {
                case .welcome: break
                case .untitled: workspace.newDocument()
                case .terminal: workspace.openTerminal()
                case .restore:
                    guard !Self.restored else { break }
                    Self.restored = true
                    // Every saved workspace comes back as a workspace of this one window.
                    for (index, snapshot) in SessionSnapshot.load().enumerated() {
                        snapshot.apply(to: index == 0 ? workspace : host.add())
                    }
                }
            }
        }
    }
}

extension Workspace {
    var hostID: ObjectIdentifier { ObjectIdentifier(self) }
}

/// Menu bar commands. They act on the focused window's workspace and are disabled when no
/// document window is focused (Settings, or no window open).
struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) private var workspace
    @FocusedValue(\.workspaceHost) private var host
    @AppStorage(WorkspaceSidebar.railKey) private var workspacesRail = false
    @AppStorage(WorkspacePlacement.key) private var workspacesPlacement = WorkspacePlacement.sidebar.rawValue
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
            Button(workspace?.currentTab == nil ? "Close Window" : {
                if case .terminal(let terminal) = workspace?.currentTab, !terminal.splits.isEmpty { return "Close Pane" }
                return "Close Tab"
            }()) {
                if let workspace, case .terminal(let terminal) = workspace.currentTab { Task { await workspace.closeFocusedPane(terminal) } }
                else if let workspace, let tab = workspace.currentTab { workspace.close(tab) }
                else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w").disabled(workspace == nil)
            Button("Show Next Tab") { workspace?.cycleTab(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control).disabled((workspace?.tabs.count ?? 0) < 2)
            Button("Show Previous Tab") { workspace?.cycleTab(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift]).disabled((workspace?.tabs.count ?? 0) < 2)
        }
        CommandGroup(after: .sidebar) {
                        Button(workspacesRail ? "Expand Workspaces Sidebar" : "Fold Workspaces Sidebar") { workspacesRail.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(host == nil || workspacesPlacement != WorkspacePlacement.sidebar.rawValue)
            Menu("Select Workspace") {
                ForEach(1...9, id: \.self) { n in
                    Button("Workspace \(n)") { if let host, n <= host.all.count { host.activate(host.all[n - 1]) } }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [.command, .control])
                }
            }.disabled(host == nil)
            Button("Next Workspace") { host?.cycle(1) }
                .keyboardShortcut("]", modifiers: [.command, .control]).disabled((host?.all.count ?? 0) < 2)
            Button("Previous Workspace") { host?.cycle(-1) }
                .keyboardShortcut("[", modifiers: [.command, .control]).disabled((host?.all.count ?? 0) < 2)
            Button("Close Workspace") { if let host { Task { await host.close(host.active) } } }
                .disabled(host == nil)
            Divider()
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
            Menu("Select Tab") {
                // ⌘1–⌘8 pick that tab, ⌘9 the last one (browser convention).
                ForEach(1...9, id: \.self) { n in
                    Button(n == 9 ? "Last Tab" : "Tab \(n)") {
                        guard let tabs = workspace?.tabs, !tabs.isEmpty else { return }
                        if n == 9 { workspace?.select(tabs[tabs.count - 1]) }
                        else if n <= tabs.count { workspace?.select(tabs[n - 1]) }
                    }.keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [.command])
                }
            }.disabled(workspace?.tabs.isEmpty != false)
            Button("Command Palette…") { workspace?.paletteVisible = true }
                .keyboardShortcut("k", modifiers: [.command]).disabled(workspace == nil)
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

/// The empty card: workflow actions for this workspace, then recent folders and files.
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

    /// The workflow in order: open a workspace, run a shell or agent in it, then review what changed.
    private var actions: [Action] {
        let terminal = Action(id: "terminal", icon: "apple.terminal", title: "New Terminal", keys: ["⌃", "⇧", "`"]) { workspace.openTerminal() }
        guard hasFolder else {
            return [
                Action(id: "folder", icon: "folder.badge.plus", title: "Open Folder as Workspace", keys: ["⌥", "⌘", "O"]) { workspace.openFolder() },
                terminal,
                Action(id: "file", icon: "doc", title: "Open File", keys: ["⌘", "O"]) { workspace.openFile() }
            ]
        }
        var list = [terminal,
                    Action(id: "quick", icon: "magnifyingglass", title: "Go to File", keys: ["⌘", "P"]) { workspace.quickOpenVisible = true },
                    Action(id: "search", icon: "text.magnifyingglass", title: "Search in Folder", keys: ["⌘", "⇧", "F"]) { workspace.searchVisible = true }]
        let changed = workspace.git.changedFiles.count
        if changed > 0 {
            list.append(Action(id: "changes", icon: "plusminus", title: "Review \(changed) Changed File\(changed == 1 ? "" : "s")", keys: ["⌃", "⇧", "G"]) { workspace.openChanges() })
        }
        return list
    }

    /// Five lines at most. Without a folder, recent folders are workspaces to resume, so they
    /// come first; with one, only files make sense.
    private var recents: [(url: URL, isFolder: Bool)] {
        let limit = 5
        guard !hasFolder else { return store.files.prefix(limit).map { (url: $0, isFolder: false) } }
        let folders = store.folders.prefix(4).map { (url: $0, isFolder: true) }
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
                    Text(hasFolder ? "RECENT FILES" : "RESUME").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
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
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 64, height: 64).accessibilityHidden(true)
            VStack(spacing: 5) {
                Text(hasFolder ? workspace.projectName : "Shibui").font(.system(size: 20, weight: .semibold)).lineLimit(1)
                if let branch = workspace.git.branchLabel, hasFolder {
                    Label(branch, systemImage: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text(hasFolder ? "Start a terminal or pick a file." : "Open a folder, run your tools, read the code.")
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
