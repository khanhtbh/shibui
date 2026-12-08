import AppKit
import SwiftUI

struct ExplorerPane: View {
    @Bindable var workspace: Workspace
    @State private var query = ""
    @AppStorage("navigator.openEditorsExpanded") private var openEditorsExpanded = true
    @State private var expanded = Set<String>()
    /// The row under the pointer, and the row whose context menu is open (outlined like Finder).
    @State private var hovered: String?
    @State private var menuTarget: String?
    @State private var rightClickMonitor: Any?

    // Only our own Cut is a move. A file URL copied by Finder or another app is a copy.
    @MainActor private static var cutChangeCount: Int?

    private var results: [ProjectNode] {
        func flatten(_ nodes: [ProjectNode]) -> [ProjectNode] {
            nodes.flatMap { node in node.children.map(flatten) ?? [node] }
        }
        return flatten(workspace.nodes).filter {
            $0.name.localizedCaseInsensitiveContains(query) || ($0.url?.path.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(workspace.projectName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Group {
                        if workspace.folderURL == nil {
                            Text("No folder open")
                        } else if let branch = workspace.git.branchLabel {
                            Label(branch, systemImage: "arrow.triangle.branch")
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Menu {
                    Button("Open Folder…") { workspace.openFolder() }
                    Button("Open File…") { workspace.openFile() }
                    Divider()
                    if let root = workspace.folderURL {
                        navigatorMenu(root, folder: true, root: true)
                        Divider()
                    }
                    Button("Collapse All") { expanded.removeAll() }
                } label: { LucideIcon(symbol: .ellipsis).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Workspace actions")
            }.padding(.horizontal, 14).padding(.top, 12)
            if !workspace.nodes.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter files", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear file filter")
                    }
                }.font(.system(size: 12)).padding(8)
                    .modifier(ShellFill(level: .field, kind: .roundedRect(8)))
                    .padding(.horizontal, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if !workspace.documents.isEmpty {
                        DisclosureGroup(isExpanded: $openEditorsExpanded) {
                        ForEach(workspace.documents) { document in
                            Button { workspace.select(document) } label: {
                                HStack(spacing: 7) {
                                    FileTypeIcon(url: document.fileURL)
                                    Text(document.fileURL?.lastPathComponent ?? "Untitled").lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if document.dirty { Circle().frame(width: 5, height: 5) }
                                    GitBadge(state: workspace.git.state(of: document.fileURL))
                                }.padding(.horizontal, 6).frame(height: 28)
                                    .modifier(ShellFill(level: .selected, visible: document.id == workspace.documentID))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .contextMenu {
                                    Button("Preview", systemImage: "eye") {
                                        workspace.select(document); if !document.isParquet { workspace.visible = true }
                                    }.disabled(document.fileURL.map(Workspace.supportsPreview) != true)
                                    Button("Preview in New Tab", systemImage: "rectangle.on.rectangle") { workspace.openPreviewTab(document) }
                                        .disabled(document.fileURL.map(Workspace.supportsPreview) != true || document.isParquet)
                                }
                            }
                            } label: {
                                Text("OPEN EDITORS").font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary).padding(.vertical, 6)
                        }
                    }
                    Text("FILES").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 16).padding(.bottom, 6)
                        .contextMenu {
                            if let root = workspace.folderURL { navigatorMenu(root, folder: true, root: true) }
                        }
                    if workspace.folderURL != nil && workspace.nodes.isEmpty {
                        Text("No files in this folder").foregroundStyle(.secondary)
                    } else if workspace.nodes.isEmpty {
                        Text("Open a folder to browse your project.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                        Button { workspace.openFolder() } label: {
                            Label(workspace.openingFolder ? "Opening…" : "Open Folder…", systemImage: "folder.badge.plus")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.disabled(workspace.openingFolder).buttonStyle(.bordered)
                    } else if query.isEmpty {
                        ForEach(workspace.nodes) { node in tree(node) }
                    } else {
                        if results.isEmpty { Text("No matching files").foregroundStyle(.secondary).padding(6) }
                        ForEach(results) { node in fileRow(node) }
                    }
                }.font(.system(size: 12)).padding(.horizontal, 10)
            }
            HStack {
                SettingsLink { Image(systemName: "gearshape") }.buttonStyle(.plain).help("Settings")
                Spacer()
                Text("\(workspace.documents.count) open").font(.caption2)
            }.foregroundStyle(.secondary).padding(14)
        }
        .onChange(of: workspace.projectName) { query = ""; expanded.removeAll() }
        // SwiftUI's contextMenu reports neither opening nor its target: note the hovered row on
        // right-click or Control-click, and clear it when any menu closes.
        .onAppear {
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
                if event.type == .rightMouseDown || event.modifierFlags.contains(.control) { menuTarget = hovered }
                return event
            }
        }
        .onDisappear { if let rightClickMonitor { NSEvent.removeMonitor(rightClickMonitor) }; rightClickMonitor = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in menuTarget = nil }
    }

    @ViewBuilder private func navigatorMenu(_ url: URL, folder: Bool, root: Bool = false) -> some View {
        let directory = folder ? url : url.deletingLastPathComponent()
        Button("New File", systemImage: "doc.badge.plus") { create(in: directory, folder: false) }
        Button("New Folder", systemImage: "folder.badge.plus") { create(in: directory, folder: true) }
        Divider()
        Button("Cut", systemImage: "scissors") { copy(url, cut: true) }.disabled(root)
        Button("Copy", systemImage: "doc.on.doc") { copy(url, cut: false) }
        Button("Paste", systemImage: "document.on.clipboard") { paste(into: directory) }
            .disabled(!NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]))
        Divider()
        Button("Preview", systemImage: "eye") { workspace.showPreview(for: url) }
            .disabled(folder || !Workspace.supportsPreview(url))
        Button("Preview in New Tab", systemImage: "rectangle.on.rectangle") { workspace.showPreview(for: url, inNewTab: true) }
            .disabled(folder || !Workspace.supportsPreview(url))
        Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string) }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { trash(url) }.disabled(root)
    }

    private func create(in directory: URL, folder: Bool) {
        let alert = NSAlert()
        alert.messageText = folder ? "New Folder" : "New File"
        let field = NSTextField(string: folder ? "Untitled Folder" : "Untitled.txt")
        field.frame.size = NSSize(width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Create"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let created = try NavigatorFiles.create(named: field.stringValue, in: directory, folder: folder)
            expanded.insert(directory.path)
            workspace.reloadNavigator()
            if !folder { workspace.load(created) }
        } catch { workspace.error = error.localizedDescription }
    }

    private func copy(_ url: URL, cut: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([url as NSURL])
        Self.cutChangeCount = cut ? board.changeCount : nil
    }

    private func paste(into directory: URL) {
        let board = NSPasteboard.general
        let move = Self.cutChangeCount == board.changeCount
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        do {
            for url in urls {
                let affected = openFiles(under: url)
                let target = try NavigatorFiles.transfer(url, into: directory, move: move)
                if move {
                    for (owner, doc, suffix) in affected {
                        doc.fileURL = suffix.reduce(target) { $0.appendingPathComponent($1) }
                        owner.monitorDocuments()
                    }
                    board.clearContents(); Self.cutChangeCount = nil
                }
            }
            expanded.insert(directory.path)
        } catch { workspace.error = error.localizedDescription }
        refreshNavigators()
    }

    private var workspaces: [Workspace] { [workspace] + WorkspaceRegistry.shared.all.filter { $0 !== workspace } }

    private func openFiles(under url: URL) -> [(Workspace, EditorDocument, [String])] {
        workspaces.flatMap { owner in
            owner.documents.compactMap { doc in
                guard let file = doc.fileURL, let suffix = NavigatorFiles.relativePath(of: file, under: url) else { return nil }
                return (owner, doc, suffix)
            }
        }
    }

    private func refreshNavigators() { for owner in workspaces { owner.reloadNavigator() } }

    private func trash(_ url: URL) {
        let affected = openFiles(under: url)
        guard !affected.contains(where: { $0.1.dirty }) else {
            workspace.error = "Save or close the unsaved files in this item before moving it to the Trash."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move ‘\(url.lastPathComponent)’ to the Trash?"
        alert.addButton(withTitle: "Move to Trash"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            for (owner, doc, _) in affected { owner.close(doc) }
            refreshNavigators()
        } catch { workspace.error = error.localizedDescription }
    }

    private func tree(_ node: ProjectNode) -> AnyView {
        if let children = node.children {
            let isExpanded = Binding(get: { expanded.contains(node.id) }, set: { value in
                if value { expanded.insert(node.id) } else { expanded.remove(node.id) }
            })
            return AnyView(FolderDisclosure(name: node.name, state: workspace.git.state(of: URL(fileURLWithPath: node.id)), isExpanded: isExpanded,
                                            highlighted: menuTarget == node.id, onHover: { hover(node.id, $0) }, rowMenu: {
                AnyView(navigatorMenu(URL(fileURLWithPath: node.id), folder: true))
            }) {
                ForEach(children) { child in tree(child) }
            })
        }
        return AnyView(fileRow(node).padding(.leading, treeIndent))
    }

    private func hover(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }

    private func fileRow(_ node: ProjectNode) -> some View {
        Button { if let url = node.url { workspace.load(url) } } label: {
            HStack(spacing: 7) {
                FileTypeIcon(url: node.url)
                Text(node.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                GitBadge(state: workspace.git.state(of: node.url))
            }.padding(.horizontal, 6).frame(height: 28)
                .modifier(ShellFill(level: .selected, visible: node.url != nil && node.url == workspace.fileURL))
                .overlay { if menuTarget == node.id { MenuTargetRing() } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(node.url == nil).help(node.url?.path ?? node.name)
            .onHover { hover(node.id, $0) }
            .contextMenu {
                if let url = node.url {
                    navigatorMenu(url, folder: false)
                }
            }
    }
}

/// A fixed chevron column plus a fixed indent per level, because the native DisclosureGroup
/// barely indents its content outside a List. File rows take the same leading inset so their
/// icons line up with sibling folders' icons. Only the label takes a double click, so a click
/// on the arrow never toggles the folder twice.
struct FolderDisclosure<Children: View>: View {
    let name: String
    var state: Git.FileState = .clean
    @Binding var isExpanded: Bool
    var highlighted = false
    var onHover: ((Bool) -> Void)? = nil
    var rowMenu: (() -> AnyView)? = nil
    @ViewBuilder var children: Children

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Button { isExpanded.toggle() } label: {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: treeIndent, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(name).accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                    .accessibilityHint(isExpanded ? "Collapse folder" : "Expand folder")
                Label { Text(name) } icon: { LucideIcon(symbol: isExpanded ? .folderOpen : .folder) }
                    .foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6).frame(height: 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    // A real double click only: a SwiftUI count-2 tap gesture would also fire on
                    // the second click of synthetic or fast single-click pairs.
                    .overlay(DoubleClickArea { isExpanded.toggle() })
                    .onHover { onHover?($0) }
                    .contextMenu { rowMenu?() }
                if !state.badge.isEmpty {
                    GitBadge(state: state).fixedSize().padding(.leading, 8).padding(.trailing, 6)
                }
            }
            .overlay { if highlighted { MenuTargetRing() } }
            if isExpanded {
                children.padding(.leading, treeIndent)
            }
        }
    }
}

/// Finder's context-menu target: an accent outline that leaves the row's own selection fill visible.
private struct MenuTargetRing: View {
    var body: some View { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.tint, lineWidth: 2) }
}

/// Width of the folder chevron column and of each nesting level.
private let treeIndent: CGFloat = 16

/// Passes single clicks through and toggles only on an AppKit double click (clickCount == 2).
private struct DoubleClickArea: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) { view.action = action }
    final class ClickView: NSView {
        var action: (() -> Void)?
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { action?() } else { super.mouseDown(with: event) }
        }
    }
}
