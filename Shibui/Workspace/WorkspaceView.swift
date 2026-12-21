import AppKit
import SwiftUI

struct ResizeCursorRegion: NSViewRepresentable {
    var adjust: (CGFloat) -> Void

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ view: CursorView, context: Context) { view.adjust = adjust }

    final class CursorView: NSView {
        var adjust: ((CGFloat) -> Void)?
        private var lastX: CGFloat?
        private var tracking: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved], owner: self)
            addTrackingArea(area)
            tracking = area
        }
        override func resetCursorRects() { addCursorRect(visibleRect, cursor: .resizeLeftRight) }
        override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        // Neighbouring NSTextView/WKWebView re-assert their own cursor on mouse moves, so claim it too.
        override func mouseMoved(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseDown(with event: NSEvent) { lastX = event.locationInWindow.x }
        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            if let lastX { adjust?(x - lastX) }
            lastX = x
        }
        override func mouseUp(with event: NSEvent) { lastX = nil }
    }
}

struct WorkspaceView: View {
    @Bindable var workspace: Workspace
    @State private var showDiagnostics = true
    // Pane widths live on the workspace, so resizing survives tab switches and focus changes.
    @AppStorage("appearance.glass") private var glassEnabled = true
    @AppStorage("appearance.shellTint") private var shellTintAmount = ShellAppearance.defaultTint
    @AppStorage("appearance.mode") private var appearanceMode = AppearanceMode.system.rawValue
    @State private var firstShownTab: UUID?
    @AppStorage("editor.theme") private var theme = "System"
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var translucent: Bool { ShellAppearance.isTranslucent(glass: glassEnabled, reduceTransparency: reduceTransparency) }

    private var palette: ThemePalette { ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark) }

    private var shellTint: Color { Color(nsColor: ThemePalette.color(palette.surface)) }

    /// Opaque content-card colors.
    private var editorColor: Color { Color(nsColor: ThemePalette.color(palette.editor)) }
    private var canvasColor: Color { Color(nsColor: ThemePalette.color(palette.preview)) }

    private static let documentTabHeight: CGFloat = 32

    private var sidebarShown: Bool { workspace.searchVisible || workspace.navigatorVisible }

    /// Leading x of the content cards: after the sidebar and its resize handle, or the 8pt gutter.
    private var cardLeading: CGFloat {
        workspace.searchVisible ? 320 : workspace.navigatorVisible ? workspace.sidebarWidth + 8 : 8
    }

    /// Leading x of the first tab: past the traffic lights and sidebar toggle, else aligned with the card.
    private var tabLeading: CGFloat { max(cardLeading, ShellAppearance.trafficLightInset + 40) }

    /// The selected tab is the first visible one and sits flush on the card, so the card's
    /// top-leading corner is squared to join it.
    private var cardJoinsTab: Bool {
        workspace.selectedTabID != nil && workspace.selectedTabID == firstShownTab && tabLeading == cardLeading
    }

    var body: some View {
        VStack(spacing: 0) {
            // Above the cards so the selected tab covers the card's shadow and seam and the two
            // read as one surface; transparent parts of the strip still show the shadow.
            documentBar.zIndex(1)
        HStack(spacing: 0) {
            if workspace.searchVisible {
                WorkspaceSearchView(files: workspace.workspaceFiles, root: workspace.workspaceRoot,
                                    open: { workspace.open($0, line: $1, column: $2) },
                                    dismiss: { workspace.searchVisible = false })
                    .frame(width: 320)
            } else if workspace.navigatorVisible {
                ExplorerPane(workspace: workspace)
                .frame(width: workspace.sidebarWidth)
                resizeHandle(label: "Navigator width", adjust: { delta in
                    workspace.sidebarWidth = min(300, max(200, workspace.sidebarWidth + delta))
                })
            }
            ZStack {
                if !workspace.documents.isEmpty {
                    documentCard
                        .opacity(workspace.cardCovered ? 0 : 1)
                        .allowsHitTesting(!workspace.cardCovered)
                        .accessibilityHidden(workspace.cardCovered)
                } else if !workspace.cardCovered {
                    WelcomeView(workspace: workspace)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(WorkspacePaneSurface(fill: editorColor))
                }
                if !workspace.terminals.tabs.isEmpty {
                    // Stay mounted whenever terminal tabs exist and hide by fading instead: the
                    // pane is no longer removed from the hierarchy on tab switches, so its
                    // HSplitView/VSplitView divider positions and PTY views survive.
                    let show = workspace.terminals.visible && !workspace.changesVisible
                    TerminalWorkspacePane(model: workspace.terminals, workspace: workspace)
                        .modifier(WorkspacePaneSurface(fill: editorColor, joinsTab: cardJoinsTab))
                        .opacity(show ? 1 : 0)
                        .allowsHitTesting(show)
                        .accessibilityHidden(!show)
                }
                if workspace.changesVisible {
                    ChangesView(workspace: workspace)
                        .modifier(WorkspacePaneSurface(fill: editorColor, joinsTab: cardJoinsTab))
                }
            }
            .padding([.trailing, .bottom], 8)
            .padding(.leading, sidebarShown ? 0 : 8)
        }
        }
        .frame(minWidth: 900, minHeight: 560)
        .transaction { transaction in transaction.animation = nil }
        .background {
            // Translucent shell: frosted desktop color with a theme wash, behind the sidebar and
            // tab strip only — content cards above are opaque. Solid when translucency is off.
            if translucent {
                ZStack {
                    ShellBackdrop()
                    shellTint.opacity(ShellAppearance.tintOpacity(shellTintAmount, increasedContrast: contrast == .increased))
                }.ignoresSafeArea()
            } else { shellTint.ignoresSafeArea() }
        }
        .background(WindowTransparency(enabled: translucent))
        .tint(Color(nsColor: ThemePalette.color(ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark).accent)))
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChromeConfiguration())
        .background(TerminalWindowGuard(workspace: workspace))
        .sheet(isPresented: $workspace.quickOpenVisible) {
            QuickOpenView(files: workspace.availableFiles, root: workspace.workspaceRoot,
                          open: { workspace.load($0); workspace.quickOpenVisible = false },
                          dismiss: { workspace.quickOpenVisible = false })
        }
        .sheet(isPresented: $workspace.goToLineVisible) {
            GoToLineView { value in
                workspace.goToLine(value)
                workspace.goToLineVisible = false
            } dismiss: { workspace.goToLineVisible = false }
        }
        .onAppear {
            workspace.monitorDocuments()
            AppearanceMode.apply(appearanceMode)
        }
        .onChange(of: appearanceMode) { _, value in AppearanceMode.apply(value) }
        // Commits, checkouts and stashes happen in the terminal or another app: re-read git state
        // when this app regains focus and when the terminal pane is put away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in workspace.refreshGit() }
        .onChange(of: workspace.cardCovered) { _, covered in if !covered { workspace.refreshGit(); if workspace.previewShowing { workspace.refresh() } } }
        .onChange(of: workspace.documents.compactMap(\.fileURL)) { workspace.monitorDocuments() }
        .onChange(of: workspace.visible) { _, value in
            if workspace.previewShowing { workspace.changed() } else { workspace.suspendPreview() }
        }

            .alert("Shibui", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
                Button("OK") { workspace.error = nil }
            } message: { Text(workspace.error ?? "") }
        }

        private func compareExternalChange(_ document: EditorDocument) {
            guard let data = document.externalChange else { return }
            let alert = NSAlert()
            alert.messageText = "External changes: \(document.fileURL?.lastPathComponent ?? "Untitled")"
            alert.informativeText = "Keep Editing preserves your buffer; saving remains blocked while disk contents differ. Reload from Disk discards your unsaved edits."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Reload from Disk")
            let comparison = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
            comparison.isEditable = false
            comparison.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            comparison.string = "YOUR UNSAVED BUFFER\n\n\(document.text)\n\nDISK VERSION\n\n\(String(data: data, encoding: .utf8) ?? "Not UTF-8 text")"
            let scroll = NSScrollView(frame: comparison.frame)
            scroll.hasVerticalScroller = true
            scroll.documentView = comparison
            comparison.isVerticallyResizable = true
            alert.accessoryView = scroll
            if alert.runModal() == .alertSecondButtonReturn {
                guard let url = document.fileURL else { return }
                do {
                    let (_, currentData) = try SourceFile.read(url)
                    guard currentData == data else {
                        workspace.reconcileExternalChange(url, result: .success(currentData))
                        workspace.error = "The file changed again while comparing. Review the latest disk version before reloading."
                        return
                    }
                    workspace.applyExternalData(data, to: document)
                } catch { workspace.error = error.localizedDescription }
            }
        }

        /// Browser-style strip (reference design): the sidebar toggle sits just before the first tab,
        /// tabs follow, and the selected tab merges into the document card below. Pane toggles are
        /// soft pills on the right, like the reference "Ask AI" button.
        private var documentBar: some View {
            HStack(spacing: 0) {
                // The toggle (28pt) sits 8pt before the first tab, wherever the tabs start.
                Color.clear.frame(width: tabLeading - 36, height: 1).accessibilityHidden(true)
                Button { workspace.navigatorVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(WorkspaceIconButtonStyle()).foregroundStyle(.secondary)
                    .help("Toggle navigator (⌘⌥S)").accessibilityLabel("Toggle project navigator")
                    .accessibilityValue(workspace.navigatorVisible ? "Visible" : "Hidden")
                    // Tabs sit on the strip's bottom edge; share their band so the centres line up.
                    .frame(height: Self.documentTabHeight).frame(maxHeight: .infinity, alignment: .bottom)
                Color.clear.frame(width: 8, height: 1).accessibilityHidden(true)
                GeometryReader { geometry in
                    let tabs = workspace.tabs
                    let width = geometry.size.width
                    let overflow = CGFloat(tabs.count) * 200 + 52 > width
                    let available = width - (overflow ? 88 : 52)
                    let tabWidth = min(200.0, max(96.0, available / CGFloat(max(1, tabs.count))))
                    let capacity = max(1, Int(available / tabWidth))
                    let selected = tabs.firstIndex { $0.id == workspace.selectedTabID } ?? 0
                    let keep = min(tabs.prefix { workspace.pinnedTabs.contains($0.id) }.count, capacity - 1)
                    let start = max(keep, selected - (capacity - keep) + 1)
                    let shown = Array(tabs.prefix(keep)) + tabs.dropFirst(start).prefix(capacity - keep)
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, tab in
                            tabButton(tab, width: tabWidth, flushLeading: index == 0 && tabLeading == cardLeading,
                                      separator: index + 1 < shown.count && shown[index + 1].id != workspace.selectedTabID,
                                      siblings: Set(shown.map(\.id)))
                        }
                        if tabs.count > shown.count {
                            Menu {
                                ForEach(tabs) { tab in Button(tab.title) { workspace.select(tab) } }
                            } label: { LucideIcon(symbol: .tabs).frame(width: 28, height: 28) }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("All open tabs")
                        }
                        Menu {
                            Button("New File") { Task { @MainActor in workspace.newDocument() } }
                            Button("New Terminal Tab") { Task { @MainActor in workspace.openTerminal() } }
                            Button("Changes") { Task { @MainActor in workspace.openChanges() } }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.visible)
                        .frame(width: 40, height: Self.documentTabHeight)
                        .help("New tab").accessibilityLabel("New tab")
                        .padding(.leading, 4)
                    }
                    .coordinateSpace(.named(Self.tabStrip))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .onAppear { firstShownTab = shown.first?.id }
                    .onChange(of: shown.first?.id) { _, value in firstShownTab = value }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            .padding(.trailing, 10)
            .frame(height: ShellAppearance.tabStripHeight, alignment: .bottom)
            // Behind everything in the strip: empty space drags the window and double-clicks like a
            // title bar, while tabs, buttons and toggles drawn on top keep their own clicks.
            .background(TitleBarHandle())
        }


    private static let tabStrip = "tabStrip"

    private func tabButton(_ tab: WorkspaceTab, width: CGFloat, flushLeading: Bool, separator: Bool, siblings: Set<UUID>) -> some View {
        let selected = workspace.selectedTabID == tab.id
        let pinned = workspace.pinnedTabs.contains(tab.id)
        return HStack(spacing: 0) {
            Button { workspace.select(tab) } label: {
                HStack(spacing: 7) {
                    switch tab {
                    case .document(let doc): FileTypeIcon(url: doc.fileURL)
                    case .preview: Image(systemName: "eye")
                        case .terminal: Image(systemName: "terminal")
                        case .changes: Image(systemName: "arrow.triangle.branch")
                    }
                    Text(tab.title).lineLimit(1).truncationMode(.middle)
                    if pinned { Image(systemName: "pin.fill").font(.caption2).accessibilityLabel("Pinned") }
                    if case .document(let doc) = tab {
                        if doc.dirty { Circle().frame(width: 5, height: 5).accessibilityLabel("Unsaved changes") }
                        GitBadge(state: workspace.git.state(of: doc.fileURL))
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.leading, 12).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            Button { workspace.close(tab) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 4)
                .accessibilityLabel("Close \(tab.title)")
        }
        .font(.system(size: 12, weight: selected ? .medium : .regular))
        .frame(width: width, height: Self.documentTabHeight)
        .modifier(WorkspaceTabSurface(selected: selected, cardColor: editorColor, showsSeparator: separator, flushLeading: flushLeading))
        .contextMenu {
            Button(pinned ? "Unpin Tab" : "Pin Tab") { workspace.togglePin(tab.id) }
            if case .document(let doc) = tab, let url = doc.fileURL, Workspace.supportsPreview(url), !doc.isParquet {
                Button("Preview in New Tab") { workspace.openPreviewTab(doc) }
            }
            if case .terminal(let terminal) = tab { Button("Rename…") { workspace.terminals.rename(terminal) } }
        }
        // Drag a tab sideways to reorder it; it takes each slot the pointer enters. A gesture is used
        // because the tab is made of buttons, which take the press before a system drag can start.
        // The slot order is read live, so a move made earlier in the same drag is never replayed.
        .highPriorityGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.tabStrip)).onChanged { value in
            // Re-set on every move: views under the pointer (title-bar handle, editor) reset the cursor.
            NSCursor.closedHand.set()
            let order = workspace.tabs.map(\.id).filter(siblings.contains)
            guard width > 0, !order.isEmpty else { return }
            let target = order[min(order.count - 1, max(0, Int(value.location.x / width)))]
            if target != tab.id { withAnimation(.snappy(duration: 0.15)) { _ = workspace.moveTab(tab.id, onto: target) } }
        }.onEnded { _ in NSCursor.arrow.set() })
        .zIndex(selected ? 1 : 0)
    }

    private func resizeHandle(label: String, adjust: @escaping (CGFloat) -> Void) -> some View {
        // Keep the drag target, cursor and keyboard/VoiceOver adjustment, without drawing a grip.
        ResizeCursorRegion(adjust: adjust).frame(width: 8)
            .help("Drag to resize").accessibilityLabel(label)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(20)
                case .decrement: adjust(-20)
                @unknown default: break
                }
            }
    }



/// Gives the empty part of the tab strip the behaviour of a title bar. The window has no visible
    /// title bar (content runs beneath it), so SwiftUI would otherwise swallow the double click and
    /// the drag. Double click does what the user's System Settings say (zoom, minimize or nothing).
    /// Placed behind the strip, so tabs, buttons and toggles on top still receive their own clicks.
    struct TitleBarHandle: NSViewRepresentable {
        func makeNSView(context: Context) -> HandleView { HandleView() }
        func updateNSView(_ view: HandleView, context: Context) {}
        final class HandleView: NSView {
            override var mouseDownCanMoveWindow: Bool { true }
            override func mouseDown(with event: NSEvent) {
                guard let window else { super.mouseDown(with: event); return }
                guard event.clickCount == 2 else { drag(window); return }
                TitleBarHandle.performDoubleClick(on: window)
            }
            /// Use AppKit's window-server drag so moving between Spaces/displays keeps the
            /// window's event and menu routing attached to the correct key window.
            private func drag(_ window: NSWindow) {
                window.isMovable = true
                defer { window.isMovable = false }
                if let event = NSApp.currentEvent { window.performDrag(with: event) }
            }
        }

        /// Mirrors AppleActionOnDoubleClick: "Maximize" (zoom), "Minimize" or "None".
        static func performDoubleClick(on window: NSWindow, preference: String? = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
            switch preference {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        }
    }

    private struct WindowChromeConfiguration: NSViewRepresentable {
        func makeNSView(context: Context) -> ChromeView { ChromeView() }
        func updateNSView(_ view: ChromeView, context: Context) { view.configure() }
        final class ChromeView: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                configure()
            }
            func configure() {
                guard let window else { return }
                window.toolbar = nil
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.styleMask.insert(.fullSizeContentView)
                // The tab strip lives in the hidden title bar, where AppKit starts a window move on any
                // press-drag over its top 32pt (SwiftUI views can't opt out), so tabs could only be
                // dragged by their bottom edge. Automatic moving is off; the empty strip
                // (TitleBarHandle) moves the window itself.
                window.isMovable = false
            }
        }
    }

    /// One card holding the document: editor and preview share it. With the preview visible,
    /// a hairline-separated split shows code and rendering side by side inside the same card.
    private var documentCard: some View {
        VStack(spacing: 0) {
            if let document = workspace.currentDocument {
                if let message = document.externalError {
                    Label("File changed externally: \(message)", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                }
                if document.externalChange != nil {
                    HStack {
                        Label("Disk changed. Your unsaved edits are preserved.", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Compare...") { compareExternalChange(document) }.controlSize(.small)
                    }.font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
                    Divider()
                }
            }
            GeometryReader { geometry in
                let only = workspace.previewOnly
                let showPreview = !only && workspace.visible
                let available = max(0, geometry.size.width - (showPreview ? 8 : 0))
                let editorWidth = showPreview ? min(max(320, available * workspace.editorFraction), max(320, available - 280)) : available
                HStack(spacing: 0) {
                    // Keep the native editors mounted to retain undo, caret and scroll across tabs.
                    editorStack(width: editorWidth).frame(width: editorWidth)
                        .frame(width: only ? 0 : editorWidth, alignment: .leading).clipped()
                        .accessibilityHidden(only).allowsHitTesting(!only)
                    if showPreview {
                        resizeHandle(label: "Editor width", adjust: { delta in
                            guard available > 0 else { return }
                            workspace.editorFraction = min(0.75, max(0.25, workspace.editorFraction + delta / available))
                        })
                        // Behind the handle: an overlay sits above the NSView and wins the cursor.
                        .background { HStack { Divider() } }
                    }
                    if showPreview || only {
                        preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(canvasColor)
                    }
                }.frame(height: geometry.size.height)
            }
            GitStatusBar(git: workspace.git, document: workspace.currentDocument, fill: editorColor)
        }
        .modifier(WorkspacePaneSurface(fill: editorColor, joinsTab: cardJoinsTab))
    }

    private func editorStack(width: CGFloat) -> some View {
        ZStack {
            ForEach(workspace.documents) { document in
                Group {
                    if let picture = document.picture {
                        // Same view as the preview pane: opens fitted to the pane, pinch or ⌘-scroll to zoom.
                        ZoomableScrollView {
                            Image(nsImage: picture).resizable().frame(width: picture.size.width, height: picture.size.height)
                                .accessibilityLabel(document.fileURL?.lastPathComponent ?? "Image")
                                .contextMenu {
                                Button("Preview") { workspace.visible = true }
                                Button("Preview in New Tab") { workspace.openPreviewTab(document) }
                            }
                        }
                    } else if document.isEditable {
                        SwiftEditor(documentID: document.id, initialText: document.text, changed: { value in
                            document.text = value
                            document.dirty = true
                            if document.id == workspace.documentID { workspace.changed() }
                        }, language: SourceLanguage.detect(document.fileURL), isActive: !workspace.previewOnly && !workspace.cardCovered && document.id == workspace.documentID, reloadVersion: document.reloadVersion, reveal: document.id == workspace.documentID ? workspace.reveal : nil,
                                    gitMarks: workspace.git.marks(for: document.fileURL),
                                    caretLine: { line in
                                        guard document.id == workspace.documentID else { return }
                                        workspace.git.loadBlame(file: document.fileURL, line: line, dirty: document.dirty)
                                    }, showPreview: workspace.documentPreview ? { workspace.visible = true } : nil,
                           previewInTab: workspace.documentPreview ? { workspace.openPreviewTab(document) } : nil,
                                    gitHunk: { line, stage in workspace.applyGitHunk(document, line: line, stage: stage) })
                    }
                }
                .opacity(document.id == workspace.documentID ? 1 : 0)
                .allowsHitTesting(document.id == workspace.documentID)
                .accessibilityHidden(document.id != workspace.documentID)
            }
        }
    }

    private func renderedDiagram(_ source: String, standalone: Bool) -> some View {
        let renderID = workspace.markdownRenderID
        let title = standalone ? "Mermaid" : "Markdown + Mermaid"
        return MarkdownPreview(source: source, diagramOnly: standalone) { error in
            guard workspace.markdownRenderID == renderID, workspace.text == source, workspace.previewShowing else { return }
            workspace.diagnostics = error ?? ""
            workspace.status = error == nil ? title : "\(title) preview failed"
        }.id(renderID)
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Preview").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Text(workspace.status).font(.caption).lineLimit(1)
                    .foregroundStyle(workspace.diagnostics.isEmpty ? Color.secondary : Color.orange)
                    .accessibilityLabel("Preview status: \(workspace.status)")
                Spacer(minLength: 8)
                if workspace.htmlSource != nil {
                    Button(workspace.htmlScriptsAllowed ? "Disable Scripts" : "Enable Scripts…") {
                        if workspace.htmlScriptsAllowed { workspace.htmlScriptsAllowed = false; return }
                        let alert = NSAlert()
                        alert.messageText = "Enable this document's scripts?"
                        alert.informativeText = "Inline JavaScript will run in an isolated web preview until you switch documents. Network, local files, popups and top-level navigation remain blocked. Only enable trusted content."
                        alert.addButton(withTitle: "Enable Scripts")
                        alert.addButton(withTitle: "Cancel")
                        if alert.runModal() == .alertFirstButtonReturn { workspace.htmlScriptsAllowed = true }
                    }.controlSize(.small)
                }
                Button {
                    if workspace.previewOnly, let tab = workspace.currentTab { workspace.close(tab) }
                    else { workspace.visible = false }
                } label: { Image(systemName: "xmark") }
                    .buttonStyle(WorkspaceIconButtonStyle()).foregroundStyle(.secondary)
                    .help("Close preview").accessibilityLabel("Close preview")
            }
            .padding(.horizontal, 12).frame(height: 36)
            Divider().opacity(0.6)
            Group {
                if let picture = workspace.currentDocument?.picture {
                    ZoomableScrollView {
                        Image(nsImage: picture).resizable().frame(width: picture.size.width, height: picture.size.height).padding(16)
                            .accessibilityLabel(workspace.fileURL?.lastPathComponent ?? "Image")
                    }
                } else if let source = workspace.htmlSource {
                    HTMLDocumentPreview(source: source, scriptsAllowed: workspace.htmlScriptsAllowed)
                        .id(workspace.htmlScriptsAllowed)
                } else if case .table(let source, let url, let parquet) = workspace.viewerOutput {
                    TabularPreview(source: source, fileURL: url, isParquet: parquet)
                } else if case .drawio(let source) = workspace.viewerOutput {
                    MarkdownPreview(source: source, drawio: true) { error in
                        guard workspace.previewShowing else { return }
                        workspace.diagnostics = error ?? ""
                        workspace.status = error == nil ? "draw.io diagram" : "draw.io preview failed"
                    }
                } else if case .mermaid(let source) = workspace.viewerOutput {
                    renderedDiagram(source, standalone: true)
                } else if let source = workspace.markdownSource {
                    renderedDiagram(source, standalone: false)
                } else {
                    ContentUnavailableView("No preview", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Preview Markdown, Mermaid, draw.io, CSV, Parquet, HTML, SVG and images here."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !workspace.diagnostics.isEmpty {
                DisclosureGroup("Preview diagnostics", isExpanded: $showDiagnostics) {
                    ScrollView {
                        Text(workspace.diagnostics).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 150)
                }.font(.caption).padding(12)
            }
        }
    }
}
