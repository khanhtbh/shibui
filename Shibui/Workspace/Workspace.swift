import AppKit
import SwiftUI

@MainActor @Observable final class EditorDocument: Identifiable {
    let id = UUID()
    let previewID = UUID()
    var hasPreviewTab = false
    var hasEditorTab = true
    /// Parquet, PDF, media and SQLite: read-only viewer tabs with no text buffer.
    var isParquet: Bool { SourceLanguage.detect(fileURL).isBinaryViewer }
    var isEditable: Bool { picture == nil && !isParquet }
    var text: String
    var fileURL: URL?
    var baseline: Data
    var dirty = false
    var picture: NSImage?
    var externalChange: Data?
    var externalError: String?
    var reloadVersion = 0
    /// Primary caret, 1-based; shown in the footer and saved with the session.
    var caret = (line: 1, column: 1)
    /// Applied once, the first time this document's editor is active (session restore).
    var initialReveal: EditorReveal?
    var needsSaveConfirmation: Bool { dirty || (fileURL == nil && picture == nil) }
    init(text: String, fileURL: URL? = nil, baseline: Data = Data()) {
        self.text = text
        self.fileURL = fileURL
        self.baseline = baseline
    }
}

/// One tab in the strip: a document or a terminal.
enum WorkspaceTab: Identifiable {
    case document(EditorDocument)
    case preview(EditorDocument)
    case terminal(TerminalTab)
    case changes(UUID)

    var id: UUID {
        switch self {
        case .changes(let id): id
        case .preview(let document): document.previewID
        case .document(let document): document.id
        case .terminal(let terminal): terminal.id
        }
    }

    @MainActor var title: String {
        switch self {
        case .preview(let document): "Preview: " + (document.fileURL?.lastPathComponent ?? "Untitled")
        case .document(let document): document.fileURL?.lastPathComponent ?? "Untitled"
        case .terminal(let terminal): terminal.title
        case .changes: "Changes"
        }
    }
}

@MainActor @Observable final class Workspace {
    let terminals = TerminalWorkspaceModel()
    let git = GitModel()
    /// Set by the window host; recents are only written for real windows, never for test workspaces.
    var recordsRecents = false
    @ObservationIgnored weak var window: NSWindow?
    /// The window's workspace list; nil for test workspaces.
    @ObservationIgnored weak var host: WorkspaceHost?
    func focusWindow() { if let host { host.activate(self) } else { window?.makeKeyAndOrderFront(nil) } }
    init() {
        terminals.openFile = { [weak self] url, line, column in self?.open(url, line: line, column: column) }
        terminals.isShown = { [weak self] tab in self?.showing(tab) ?? false }
    }

    /// The tab is what you are looking at: app active, this window key, this workspace and tab in front.
    func showing(_ tab: TerminalTab) -> Bool {
        NSApp.isActive && window?.isKeyWindow == true && (host == nil || host?.active === self)
            && terminals.visible && !changesVisible && terminals.selectedID == tab.id
    }

    /// Coming back to the app or window counts as looking at the terminal in front.
    func clearSeenAttention() {
        if let tab = terminals.selectedTab, tab.needsAttention, showing(tab) { tab.needsAttention = false }
    }
    var nodes: [ProjectNode] = []
    var projectName = "Shibui"
    var openingFolder = false
    static let navigatorVisibilityKey = "navigator.visible"
    /// Saved for real windows only (see `recordsRecents`), so tests never touch the user's setting.
    var navigatorVisible = true {
        didSet { if recordsRecents { UserDefaults.standard.set(navigatorVisible, forKey: Self.navigatorVisibilityKey) } }
    }

    /// Pane sizes persist across tab switches via UserDefaults (only saved for real windows).
    static let sidebarWidthKey = "layout.sidebarWidth"
    static let editorFractionKey = "layout.editorFraction"
static let defaultSidebarWidth: CGFloat = 220
static let defaultEditorFraction: CGFloat = 0.6

func resetLayout() {
    sidebarWidth = Self.defaultSidebarWidth
    editorFraction = Self.defaultEditorFraction
}

    var sidebarWidth: CGFloat = 220 {
        didSet { if recordsRecents { UserDefaults.standard.set(sidebarWidth, forKey: Self.sidebarWidthKey) } }
    }

    var editorFraction: CGFloat = 0.6 {
        didSet { if recordsRecents { UserDefaults.standard.set(editorFraction, forKey: Self.editorFractionKey) } }
    }

    var windowTitle: String {
        folderURL != nil ? projectName : currentTab?.title ?? "Shibui"
    }
    var folderURL: URL?
    var workspaceRoot: URL? { folderURL }
    var documents: [EditorDocument] = []
    var selectedIndex = 0
    var currentDocument: EditorDocument? { documents.indices.contains(selectedIndex) ? documents[selectedIndex] : nil }
    var text: String { get { currentDocument?.text ?? "" } set { currentDocument?.text = newValue } }
    var documentID: UUID? { currentDocument?.id }
    var fileURL: URL? { get { currentDocument?.fileURL } set { currentDocument?.fileURL = newValue } }
    var baseline: Data { get { currentDocument?.baseline ?? Data() } set { currentDocument?.baseline = newValue } }
    var dirty: Bool { get { currentDocument?.dirty ?? false } set { currentDocument?.dirty = newValue } }

    /// The user's tab arrangement (document and terminal ids). New tabs are appended.
    var tabOrder: [UUID] = []
    var pinnedTabs: Set<UUID> = []
    /// A terminal tab covers the document card while `terminals.visible`; the document stays
    /// current underneath, so its editor keeps undo, caret and scroll.
    private(set) var previewSelected = false
    var previewOnly: Bool { previewSelected || currentDocument?.isParquet == true }
    var previewShowing: Bool { !cardCovered && (visible || previewOnly) }
    var currentTab: WorkspaceTab? {
        if changesVisible { return .changes(changesID) }
        return terminals.visible ? terminals.selectedTab.map(WorkspaceTab.terminal) : currentDocument.map { previewSelected ? .preview($0) : .document($0) }
    }

    /// The Changes tab (at most one). Like a terminal tab it covers the document card, which stays current underneath.
    let changesID = UUID()
    private(set) var changesOpen = false
    private(set) var changesVisible = false
    /// A terminal or the Changes view covers the document card.
    var cardCovered: Bool { terminals.visible || changesVisible }

    func openChanges() {
        if !changesOpen { changesOpen = true; tabOrder.append(changesID) }
        terminals.visible = false
        changesVisible = true
    }

    private func closeChanges() {
        guard changesOpen else { return }
        let wasVisible = changesVisible
        changesOpen = false
        changesVisible = false
        forgetTab(changesID)
        guard wasVisible else { return }
        if let currentDocument { select(currentDocument, force: true, asPreview: previewSelected) }
        else if let terminal = terminals.selectedTab ?? terminals.tabs.last { select(terminal) }
    }
    var selectedTabID: UUID? { currentTab?.id }

    /// Strip order: pinned first, then the user's arrangement, then creation order.
    var tabs: [WorkspaceTab] {
        let all = documents.filter(\.hasEditorTab).map(WorkspaceTab.document)
            + documents.filter(\.hasPreviewTab).map(WorkspaceTab.preview) + terminals.tabs.map(WorkspaceTab.terminal)
            + (changesOpen ? [.changes(changesID)] : [])
        let rank = Dictionary(tabOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        func key(_ item: (offset: Int, element: WorkspaceTab)) -> (Int, Int, Int) {
            (pinnedTabs.contains(item.element.id) ? 0 : 1, rank[item.element.id] ?? .max, item.offset)
        }
        return all.enumerated().sorted { key($0) < key($1) }.map(\.element)
    }

    /// Drop `id` onto `target`: it takes the target's place, moving the tabs between over by one.
    @discardableResult func moveTab(_ id: UUID, onto target: UUID) -> Bool {
        var ids = tabs.map(\.id)
        guard id != target, pinnedTabs.contains(id) == pinnedTabs.contains(target), let from = ids.firstIndex(of: id) else { return false }
        ids.remove(at: from)
        guard let to = ids.firstIndex(of: target) else { return false }
        ids.insert(id, at: from <= to ? to + 1 : to)
        tabOrder = ids
        return true
    }

    private func forgetTab(_ id: UUID) {
        tabOrder.removeAll { $0 == id }
        pinnedTabs.remove(id)
    }

    func togglePin(_ id: UUID) {
        if pinnedTabs.remove(id) == nil { pinnedTabs.insert(id) }
    }

    /// ⌃Tab / ⌃⇧Tab: the next or previous tab in strip order, wrapping at the ends.
    func cycleTab(by step: Int) {
        let all = tabs
        guard !all.isEmpty else { return }
        let current = all.firstIndex { $0.id == selectedTabID } ?? (step > 0 ? -1 : 0)
        select(all[((current + step) % all.count + all.count) % all.count])
    }

    func select(_ tab: WorkspaceTab) {
        switch tab {
        case .preview(let document): select(document, asPreview: true)
        case .document(let document): select(document)
        case .terminal(let terminal): select(terminal)
        case .changes: openChanges()
        }
    }

    func select(_ terminal: TerminalTab) {
        changesVisible = false
        terminals.visible = true
        terminals.select(terminal)
    }

    func close(_ tab: WorkspaceTab) {
        switch tab {
        case .preview(let document): closePreview(document)
        case .document(let document): close(document)
        case .terminal(let terminal): Task { await closeTerminalTab(terminal) }
        case .changes: closeChanges()
        }
    }

    func openTerminal(at directory: URL? = nil) {
        let count = terminals.tabs.count
        terminals.openTerminal(in: self, at: directory)
        if terminals.tabs.count > count, let id = terminals.selectedID { tabOrder.append(id) }
        else if let message = terminals.error { error = message; terminals.error = nil }
    }

    /// Closes the whole terminal tab, including every split pane. `confirmed` skips the
    /// running-process prompt, matching the tab-close flow.
    @discardableResult func closeTerminalTab(_ terminal: TerminalTab, confirmed: Bool = false) async -> Bool {
        guard await terminals.close(terminal, confirmed: confirmed) else { return false }
        forgetTab(terminal.id)
        return true
    }

    /// ⌘W in a terminal tab closes only the focused pane; the last pane takes the tab with it.
    @discardableResult func closeFocusedPane(_ terminal: TerminalTab, confirmed: Bool = false) async -> Bool {
        guard await terminals.closePane(terminal.focusedSession, in: terminal, confirmed: confirmed) else { return false }
        if !terminals.tabs.contains(where: { $0 === terminal }) { forgetTab(terminal.id) }
        return true
    }

    @discardableResult func closeTerminal(_ terminal: TerminalTab) async -> Bool {
        guard await terminals.close(terminal) else { return false }
        forgetTab(terminal.id)
        return true
    }

    var automatic = true
    var visible = false
    var viewerOutput: PreviewOutput?
    var markdownSource: String?
    var htmlSource: String?
    var htmlScriptsAllowed = false
    var documentPreview: Bool { previewPlugin != nil || currentDocument?.picture != nil }
    /// Document and text of the preview output on screen; refresh() skips work when they match.
    private var renderedKey: Int?
    private var previewKey: Int { var hasher = Hasher(); hasher.combine(documentID); hasher.combine(text); return hasher.finalize() }
    var hasPreviewOutput: Bool { markdownSource != nil || htmlSource != nil || viewerOutput != nil }
    /// The preview stays mounted (hidden when not shown) while the split is on or the document has a
    /// preview tab, so switching back shows it at once and it can catch up while hidden.
    var previewMounted: Bool { documentPreview && (visible || previewOnly || currentDocument?.hasPreviewTab == true) }
    var previewPlugin: (any PreviewPlugin)? { currentDocument == nil ? nil : PluginRegistry.builtin.preview(SourceLanguage.detect(fileURL)) }
    var status = "Choose a supported document to preview."
    var error: String?
    var diagnostics = ""
    var reveal: EditorReveal?
    var quickOpenVisible = false
    var searchVisible = false
    var goToLineVisible = false
    var paletteVisible = false
    private var revision = 0
    private var debounce: Task<Void, Never>?
    private var active: Task<Void, Never>?
    private var pending = false
    private let fileMonitor = ExternalFileMonitor()
    @ObservationIgnored private var folderWatcher: FolderWatcher?

    var workspaceFiles: [URL] { WorkspaceFiles.flatten(nodes) }
    var availableFiles: [URL] {
        var seen = Set<URL>()
        return (workspaceFiles + documents.compactMap(\.fileURL)).filter { seen.insert($0.standardizedFileURL).inserted }
    }

    func monitorDocuments() {
        fileMonitor.start(urls: documents.filter { !$0.isParquet }.compactMap(\.fileURL)) { [weak self] url, result in
            self?.reconcileExternalChange(url, result: result)
        }
    }

    func reconcileExternalChange(_ url: URL, result: Result<Data, Error>) {
        guard let document = documents.first(where: { $0.fileURL == url }) else { return }
        switch result {
        case .failure(let error):
            document.externalError = error.localizedDescription
        case .success(let data):
            document.externalError = nil
            guard data != document.baseline else { document.externalChange = nil; return }
            if document.dirty {
                document.externalChange = data
                return
            }
            applyExternalData(data, to: document)
        }
    }

    func applyExternalData(_ data: Data, to document: EditorDocument) {
        if document.picture != nil {
            guard let picture = NSImage(data: data) else { document.externalError = "Cannot decode externally changed image."; return }
            document.picture = picture
        } else {
            guard let text = String(data: data, encoding: .utf8) else { document.externalError = "Externally changed file is not UTF-8 text."; return }
            document.text = text
            document.reloadVersion += 1
        }
        document.baseline = data
        document.dirty = false
        document.externalChange = nil
        document.externalError = nil
        refreshGit()
        if document.id == documentID { changed() }
    }

    func edited(_ value: String) {
        text = value
        dirty = true
        changed()
    }

    func open(_ url: URL, line: Int, column: Int = 1) {
        load(url)
        guard currentDocument?.fileURL == url.resolvingSymlinksInPath().standardizedFileURL else { return }
        reveal = EditorReveal(line: line, column: column, id: UUID())
    }

    func goToLine(_ value: String) {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard currentDocument?.isEditable == true, !previewOnly, (1...2).contains(parts.count), parts.allSatisfy({ ($0 ?? 0) > 0 }), let line = parts.first ?? nil else {
            error = "Enter a positive line number or line:column for an open text document."
            return
        }
        reveal = EditorReveal(line: line, column: max(1, (parts.count > 1 ? parts[1] : nil) ?? 1), id: UUID())
    }

    func newDocument() {
        let document = EditorDocument(text: "")
        append(document)
    }

    private func append(_ document: EditorDocument) {
        documents.append(document)
        tabOrder.append(document.id)
        select(document, force: true)
    }

    func select(_ document: EditorDocument, force: Bool = false, asPreview: Bool = false) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }),
              force || index != selectedIndex || cardCovered || asPreview != previewSelected else { return }
        if !asPreview && !document.hasEditorTab {
            document.hasEditorTab = true
            tabOrder.append(document.id)
        }
        previewSelected = asPreview
        terminals.visible = false
        changesVisible = false
        // Same document (its editor/preview tab, or back from a terminal): keep the rendered
        // preview; refresh() below is a no-op unless the text changed.
        if document.id != documentID || !hasPreviewOutput {
            stop()
            diagnostics = ""
            selectedIndex = index
            reveal = nil
            status = SourceLanguage.detect(fileURL).previewDescription
            if document.picture != nil { status = "Image viewer" }
        }
        if previewPlugin != nil {
            automatic = true
            refresh()
        }
    }

    func openPreviewTab(_ document: EditorDocument) {
        guard let url = document.fileURL, Self.supportsPreview(url) else { return }
        if document.isParquet { select(document); return } // Already a read-only table tab.
        if !document.hasPreviewTab {
            document.hasPreviewTab = true
            tabOrder.append(document.previewID)
        }
        select(document, asPreview: true)
    }

    private func closePreview(_ document: EditorDocument) {
        guard document.hasPreviewTab else { return }
        if !document.hasEditorTab {
            close(document)
            return
        }
        document.hasPreviewTab = false
        forgetTab(document.previewID)
        if document.id == documentID && previewSelected {
            if cardCovered { previewSelected = false } else { select(document) }
        }
    }

    func close(_ document: EditorDocument, confirm: ((EditorDocument) -> Bool)? = nil) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        if document.hasPreviewTab && document.hasEditorTab {
            document.hasEditorTab = false
            forgetTab(document.id)
            if document.id == documentID {
                if cardCovered { previewSelected = true } else { select(document, asPreview: true) }
            }
            return
        }
        if document.needsSaveConfirmation {
            guard confirm?(document) ?? confirmDiscard(document) else { return }
        }
        forgetTab(document.previewID)
        forgetTab(document.id)
        if document.id != documentID {
            documents.remove(at: index)
            if index < selectedIndex { selectedIndex -= 1 }
            return
        }
        stop()
        markdownSource = nil
        diagnostics = ""
        previewSelected = false
        documents.remove(at: selectedIndex)
        selectedIndex = max(0, min(selectedIndex, documents.count - 1))
        status = documents.isEmpty ? "No document open" : SourceLanguage.detect(fileURL).previewDescription
        // A terminal or Changes tab, if shown, covers the document card; the next document stays current under it.
        if let currentDocument {
            previewSelected = !currentDocument.hasEditorTab
            if !cardCovered { select(currentDocument, force: true, asPreview: previewSelected) }
        }
        else if documents.isEmpty, let terminal = terminals.selectedTab ?? terminals.tabs.last { select(terminal) }
    }

    func confirmAllDocuments() -> Bool {
            for document in documents where document.needsSaveConfirmation {
                guard confirmDiscard(document) else { return false }
        }
            return true
        }

    func changed() {
        guard currentDocument != nil else { return }
        revision += 1
        debounce?.cancel()
        guard previewMounted, automatic, previewPlugin != nil else { return }
        // Shown: render after a short typing pause. Hidden (preview tab not focused, or card covered):
        // catch up only once the user has been idle for a while, so switching to it is instant.
        // ponytail: fixed 2 s idle; make it a setting if it feels wrong for big diagrams.
        let delay: Duration = previewShowing ? .milliseconds(500) : .seconds(2)
        if previewShowing { status = "Waiting for typing pause" }
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.refresh()
        }
    }

    func refresh() {
        guard previewMounted else { return }
        guard let plugin = previewPlugin else {
            status = SourceLanguage.detect(fileURL).previewDescription
            return
        }
        debounce?.cancel()
        let key = previewKey
        guard key != renderedKey || !hasPreviewOutput else { return }
        if active != nil { pending = true; return }
        pending = false
        let current = revision
        let request = PreviewRequest(source: text, fileURL: fileURL)
        status = "Rendering preview..."
        diagnostics = ""
        active = Task { [weak self] in
            do {
                let output = try await plugin.render(request)
                try Task.checkCancellation()
                if let self, self.revision == current, self.previewMounted {
                    self.renderedKey = key
                    switch output {
                    case .markdown(let source):
                        self.markdownSource = source
                        self.status = "Rendering Markdown..."
                    case .mermaid, .drawio, .table, .file:
                        self.viewerOutput = output
                        self.status = plugin.summary
                    case .html(let source):
                        self.htmlSource = source
                        self.status = "HTML / SVG · " + (self.htmlScriptsAllowed ? "Scripts enabled" : "Scripts blocked")
                    }
                }
            } catch is CancellationError {
            } catch {
                if let self, self.revision == current {
                    self.diagnostics = error.localizedDescription
                    self.status = "Preview failed"
                }
            }
            guard let self else { return }
            self.active = nil
            if self.pending, self.previewMounted { self.refresh() }
        }
    }

    func stop() {
        revision += 1
        renderedKey = nil
        markdownSource = nil
        htmlSource = nil
        viewerOutput = nil
        htmlScriptsAllowed = false
        automatic = false
        pending = false
        debounce?.cancel()
        active?.cancel()
        status = "Preview paused"
    }

    func suspendPreview() {
        let preference = automatic
        stop()
        automatic = preference
    }

    func shutdown() async {
        fileMonitor.stop()
        folderWatcher = nil
        stop()
        await active?.value
    }

    func confirmDiscard(_ document: EditorDocument, response: NSApplication.ModalResponse? = nil) -> Bool {
        guard document.needsSaveConfirmation else { return true }
        let alert = NSAlert()
        alert.messageText = "Unsaved source changes"
        alert.informativeText = "Save \(document.fileURL?.lastPathComponent ?? "Untitled") before closing?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        switch response ?? alert.runModal() {
        case .alertFirstButtonReturn: return save(document)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

/// Re-reads branch and per-file state, then the line marks of every saved open document.
    func refreshGit() {
        git.refresh(documents: documents.compactMap { document in
            guard let url = document.fileURL, document.isEditable else { return nil }
            return (url, document.text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
        })
    }

    /// Gutter hunk action. Works on the saved file, so unsaved edits must be saved first;
    /// a discard rewrites the file on disk, which the file monitor then reloads.
    func applyGitHunk(_ document: EditorDocument, line: Int, stage: Bool) {
        guard let url = document.fileURL else { return }
        guard !document.dirty else {
            error = "Save \(url.lastPathComponent) before \(stage ? "staging" : "discarding") a change."
            return
        }
        if !stage {
            let alert = NSAlert()
            alert.messageText = "Discard this change?"
            alert.informativeText = "The lines go back to their last staged or committed version. This can't be undone."
            alert.addButton(withTitle: "Discard Change").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task {
            do { try await git.applyHunk(file: url, line: line, stage: stage) }
            catch { self.error = (error as? Git.Failure)?.message ?? error.localizedDescription }
            refreshGit()
        }
    }

    @discardableResult func save(_ document: EditorDocument? = nil) -> Bool {
        guard let document = document ?? currentDocument else { return false }
        guard document.isEditable else { return true }
        do {
            if let fileURL = document.fileURL {
                document.baseline = try SourceFile.save(document.text, to: fileURL, baseline: document.baseline)
            } else {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Untitled.txt"
                guard panel.runModal() == .OK, let url = panel.url else { return false }
                try Data(document.text.utf8).write(to: url, options: .atomic)
                document.fileURL = url
                document.baseline = Data(document.text.utf8)
                if recordsRecents { RecentStore.shared.note(url, .file) }
            }
            document.dirty = false
            document.externalChange = nil
            document.externalError = nil
            monitorDocuments()
            refreshGit()
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func openFile() {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    private var navigatorRevision = 0
    func reloadNavigator() {
        guard let root = folderURL else { return }
        navigatorRevision += 1
        let revision = navigatorRevision
        Task {
            do {
                let updated = try await Task.detached { try FolderReader.read(root) }.value
                guard root == folderURL, revision == navigatorRevision else { return }
                nodes = updated
                refreshGit()
            } catch { if root == folderURL, revision == navigatorRevision { self.error = error.localizedDescription } }
        }
    }

    func openFolder() {
        guard !openingFolder, let root = chooseFolder() else { return }
        // In a window, a folder becomes its own workspace unless this one is still empty.
        if let host { host.open(root); return }
        guard !terminals.hasRunningSessions else { error = "Close active terminals before switching workspaces."; return }
        openFolder(at: root)
    }

    func openFolder(at root: URL) {
        guard !terminals.hasRunningSessions else { error = "Close active terminals before switching workspaces."; return }
        // The same folder in two windows would give two editors competing over the same files.
        if let other = WorkspaceRegistry.shared.workspace(openingFolder: root, excluding: self) { other.focusWindow(); return }
        guard !openingFolder, confirmAllDocuments() else { return }
        openingFolder = true
        Task {
            do {
                let result = try await Task.detached {
                    try FolderReader.read(root)
                }.value
                guard confirmAllDocuments() else { openingFolder = false; return }
                stop()
                diagnostics = ""
                folderURL = root
                folderWatcher = FolderWatcher(root: root) { [weak self] in Task { @MainActor in self?.reloadNavigator() } }
                if recordsRecents { RecentStore.shared.note(root, .folder) }
                projectName = root.lastPathComponent
                nodes = result
                for document in documents { forgetTab(document.id); forgetTab(document.previewID) }
                previewSelected = false
                documents = []
                if let terminal = terminals.selectedTab { select(terminal) }
                selectedIndex = 0
                git.onReady = { [weak self] in self?.refreshGit() }
                git.onChange = { [weak self] in self?.refreshGit() }
                git.reset(folder: root)
                status = "Choose a file to start editing."
            } catch { self.error = error.localizedDescription }
            openingFolder = false
        }
    }

    static func supportsPreview(_ url: URL) -> Bool {
        isRasterImage(url) || PluginRegistry.builtin.preview(SourceLanguage.detect(url)) != nil
    }

    private static func isRasterImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased())
    }

    func showPreview(for url: URL, inNewTab: Bool = false) {
        guard Self.supportsPreview(url) else { return }
        let target = WorkspaceRegistry.shared.holder(of: url, excluding: self)?.workspace ?? self
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        if inNewTab, let existing = target.documents.first(where: { $0.fileURL == canonical }) {
            target.openPreviewTab(existing)
            if target !== self { target.focusWindow() }
            return
        }
        target.load(url)
        if target.fileURL == url.resolvingSymlinksInPath().standardizedFileURL, target.documentPreview {
            if inNewTab, let document = target.currentDocument {
                target.openPreviewTab(document)
                if document.hasPreviewTab { target.close(document) }
            }
            else if !target.previewOnly { target.visible = true }
            if target !== self { target.focusWindow() }
        }
    }

    func load(_ url: URL) {
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        if let existing = documents.first(where: { $0.fileURL == url }) {
            select(existing)
            return
        }
        // Another window already has this file open: show that one instead of creating a
        // second buffer that would fight it over saves.
        if let holder = WorkspaceRegistry.shared.holder(of: url, excluding: self) {
            holder.workspace.select(holder.document)
            holder.workspace.focusWindow()
            return
        }
        do {
            if SourceLanguage.detect(url).isBinaryViewer {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw ShibuiError.message("This viewer requires a regular file.")
                }
                append(EditorDocument(text: "", fileURL: url))
                if recordsRecents { RecentStore.shared.note(url, .file) }
                return
            }
            if Self.isRasterImage(url) {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                      let picture = NSImage(contentsOf: url) else { throw ShibuiError.message("Cannot decode this image file.") }
                let document = EditorDocument(text: "", fileURL: url)
                document.picture = picture
                append(document)
                if recordsRecents { RecentStore.shared.note(url, .file) }
                return
            }
            let (source, data) = try SourceFile.read(url)
            let document = EditorDocument(text: source, fileURL: url, baseline: data)
            append(document)
            status = SourceLanguage.detect(url).previewDescription
            if recordsRecents { RecentStore.shared.note(url, .file) }
            refreshGit()
        } catch { self.error = error.localizedDescription }
    }
}
