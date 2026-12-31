import AppKit
import SwiftUI

enum ResizeCursorAxis {
    case horizontal, vertical
}

struct ResizeCursorRegion: NSViewRepresentable {
    var axis: ResizeCursorAxis = .horizontal
    var adjust: (CGFloat) -> Void

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ view: CursorView, context: Context) { view.axis = axis; view.adjust = adjust }

    final class CursorView: NSView {
        var axis: ResizeCursorAxis = .horizontal
        var adjust: ((CGFloat) -> Void)?
        /// Whole-drag callbacks: offset along the axis since mouse-down (SwiftUI direction: right/down
        /// positive), then the final offset on release.
        var drag: ((CGFloat) -> Void)?
        var dragEnded: ((CGFloat) -> Void)?
        private var lastX: CGFloat?
        private var origin: CGFloat?
        private var tracking: NSTrackingArea?
        private var cursor: NSCursor { axis == .horizontal ? .resizeLeftRight : .resizeUpDown }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved], owner: self)
            addTrackingArea(area)
            tracking = area
        }
        override func resetCursorRects() { addCursorRect(visibleRect, cursor: cursor) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func cursorUpdate(with event: NSEvent) { cursor.set() }
        // Neighbouring NSTextView/WKWebView re-assert their own cursor on mouse moves, so claim it too.
        override func mouseMoved(with event: NSEvent) { cursor.set() }
        /// Window y grows upward; SwiftUI's grows downward.
        private func position(_ event: NSEvent) -> CGFloat {
            axis == .horizontal ? event.locationInWindow.x : -event.locationInWindow.y
        }
        /// True while any divider is dragged. Terminals read it as a live resize, so SwiftTerm
        /// coalesces their reflow to one per frame instead of one per mouse event (the flicker).
        @MainActor static var isDragging = false
        /// Where the drag loop reads events; tests substitute a scripted sequence.
        @MainActor static var nextDragEvent: (NSWindow) -> NSEvent? = {
            $0.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true)
        }

        /// NSSplitView-style: the drag runs in its own event loop, so no other view (terminal,
        /// editor, hosting view) sees the mouse and swaps the cursor until the button is released.
        override func mouseDown(with event: NSEvent) {
            lastX = position(event)
            origin = lastX
            guard let window else { return } // unit tests drive mouseDragged/mouseUp directly
            Self.isDragging = true
            window.disableCursorRects()
            cursor.push()
            defer {
                NSCursor.pop()
                window.enableCursorRects()
                window.invalidateCursorRects(for: self)
                Self.isDragging = false
                lastX = nil
                origin = nil
            }
            while let next = Self.nextDragEvent(window) {
                if next.type == .leftMouseUp { mouseUp(with: next); break }
                mouseDragged(with: next)
            }
        }
        override func mouseDragged(with event: NSEvent) {
            let x = position(event)
            if let lastX { adjust?(x - lastX) }
            lastX = x
            if let origin { drag?(x - origin) }
            cursor.set()
        }
        override func mouseUp(with event: NSEvent) {
            if let origin { dragEnded?(position(event) - origin) }
            lastX = nil
            origin = nil
        }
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
    /// Horizontal offset of the scrolling tab strip (0 at the start, negative once scrolled).
    @State private var tabOffset: CGFloat = 0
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

    /// Leading x of the content cards: the 8pt gutter (the navigator now sits on the right).
    private let cardLeading: CGFloat = 8

    /// Leading x of the first tab. In a window the workspaces sidebar holds the traffic lights, so tabs
    /// align with the card; a bare WorkspaceView (tests) leaves room for them.
    private var tabLeading: CGFloat { sidebarPlaced ? cardLeading : ShellAppearance.trafficLightInset }
    @AppStorage(WorkspacePlacement.key) private var placement = WorkspacePlacement.sidebar.rawValue
    /// The workspaces sidebar holds the traffic lights; with the bottom bar (or no host, in tests) the tabs leave room.
    private var sidebarPlaced: Bool { workspace.host != nil && placement == WorkspacePlacement.sidebar.rawValue }

    /// The selected tab is the first visible one and sits flush on the card, so the card's
    /// top-leading corner is squared to join it.
    private var cardJoinsTab: Bool {
        workspace.selectedTabID != nil && workspace.selectedTabID == firstShownTab && tabLeading == cardLeading
    }

    var body: some View {
        HStack(spacing: 0) {
        if let host = workspace.host, sidebarPlaced { WorkspaceSidebar(host: host) }
        VStack(spacing: 0) {
            // Above the cards so the selected tab covers the card's shadow and seam and the two
            // read as one surface; transparent parts of the strip still show the shadow.
            documentBar.zIndex(1)
        HStack(spacing: 0) {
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
            .padding([.leading, .bottom], 8)
            .padding(.trailing, sidebarShown ? 0 : 8)
            // Files panel on the right (Herdr-style); the workspaces sidebar owns the left.
            if workspace.searchVisible {
                WorkspaceSearchView(files: workspace.workspaceFiles, root: workspace.workspaceRoot,
                                    open: { workspace.open($0, line: $1, column: $2) },
                                    dismiss: { workspace.searchVisible = false })
                    .frame(width: 320)
            } else if workspace.navigatorVisible {
                resizeHandle(label: "Navigator width", adjust: { delta in
                    workspace.sidebarWidth = min(300, max(200, workspace.sidebarWidth - delta))
                })
                ExplorerPane(workspace: workspace)
                .frame(width: workspace.sidebarWidth)
            }
        }
            if let host = workspace.host, !sidebarPlaced { WorkspaceBar(host: host) }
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
        .sheet(isPresented: $workspace.quickOpenVisible) {
            QuickOpenView(files: workspace.availableFiles, root: workspace.workspaceRoot,
                          open: { workspace.load($0); workspace.quickOpenVisible = false },
                          dismiss: { workspace.quickOpenVisible = false })
        }
        .sheet(isPresented: $workspace.paletteVisible) {
            CommandPaletteView(items: NSApp.mainMenu.map { CommandPaletteItem.commands(in: $0) } ?? []
                               + ThemeStore.shared.themes.map { CommandPaletteItem(title: "Theme › " + $0.name, shortcut: "", action: .theme($0.name)) },
                               dismiss: { workspace.paletteVisible = false })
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspace.refreshGit()
            workspace.clearSeenAttention()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object as? NSWindow === workspace.window { workspace.clearSeenAttention() }
        }
        .onChange(of: workspace.cardCovered) { _, covered in if !covered { workspace.refreshGit(); workspace.refresh() } }
        .onChange(of: workspace.documents.compactMap(\.fileURL)) { workspace.monitorDocuments() }
        .onChange(of: workspace.visible) { _, value in
            if workspace.previewMounted { workspace.refresh() } else { workspace.suspendPreview() }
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
                Color.clear.frame(width: tabLeading, height: 1).accessibilityHidden(true)
                GeometryReader { geometry in
                    let tabs = workspace.tabs
                    // Tabs end at the editor card's edge, not above the files/search panel. The strip
                    // already ends 38pt short of the window (toggle + padding); the panel takes the rest.
                    let panel: CGFloat = workspace.searchVisible ? 320 : workspace.navigatorVisible ? workspace.sidebarWidth + 8 : 0
                    let available = max(1, geometry.size.width - max(0, panel - 38) - 52)
                    let layout = TabStripLayout(count: tabs.count, selected: tabs.firstIndex { $0.id == workspace.selectedTabID }, available: available)
                    let strip = HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            tabButton(tab, width: layout.widths[index], compact: layout.compact && tab.id != workspace.selectedTabID,
                                      flushLeading: index == 0 && tabLeading == cardLeading,
                                      separator: index + 1 < tabs.count && tabs[index + 1].id != workspace.selectedTabID,
                                      slot: { x in layout.slot(at: x).map { tabs[$0].id } })
                        }
                    }
                    .coordinateSpace(.named(Self.tabStrip))
                    HStack(alignment: .bottom, spacing: 0) {
                        if layout.scrolls {
                            ScrollViewReader { proxy in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    // Full strip height plus 1pt below, so the selected tab's shadow
                                    // and its cover over the card's top hairline are not clipped.
                                    strip.frame(height: geometry.size.height, alignment: .bottom).padding(.bottom, 1)
                                        .background(GeometryReader { content in
                                            Color.clear.preference(key: TabStripOffset.self, value: content.frame(in: .named(Self.tabScroll)).minX)
                                        })
                                }
                                .coordinateSpace(.named(Self.tabScroll))
                                .onPreferenceChange(TabStripOffset.self) { tabOffset = $0 }
                                .frame(width: available, height: geometry.size.height + 1).padding(.bottom, -1)
                                .mask(TabStripFade(leading: tabOffset < -0.5, trailing: tabOffset + layout.widths.reduce(0, +) > available + 0.5))
                                // After layout, so the first reveal lands too; a nil anchor scrolls only as far as needed.
                                .task(id: "\(workspace.selectedTabID?.uuidString ?? "")-\(tabs.count)") {
                                    if let id = workspace.selectedTabID { withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(id) } }
                                }
                            }
                        } else {
                            strip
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    // The card squares its corner only while the first tab sits at the strip's start.
                    .onAppear { firstShownTab = tabs.first?.id }
                    .onChange(of: layout.scrolls && tabOffset < -0.5 ? nil : tabs.first?.id) { _, value in firstShownTab = value }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                Button { workspace.navigatorVisible.toggle() } label: {
                    PaneToggleIcon(edge: .trailing, open: workspace.navigatorVisible || workspace.searchVisible)
                }
                    .buttonStyle(WorkspaceIconButtonStyle())
                    .foregroundStyle(workspace.navigatorVisible ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .help(workspace.navigatorVisible ? "Hide files (⌥⌘S)" : "Show files (⌥⌘S)").accessibilityLabel("Toggle project navigator")
                    .accessibilityValue(workspace.navigatorVisible ? "Visible" : "Hidden")
                    // Tabs sit on the strip's bottom edge; share their band so the centres line up.
                    .frame(height: Self.documentTabHeight).frame(maxHeight: .infinity, alignment: .bottom)
            }
            .padding(.trailing, 10)
            .frame(height: ShellAppearance.tabStripHeight, alignment: .bottom)
            // Behind everything in the strip: empty space drags the window and double-clicks like a
            // title bar, while tabs, buttons and toggles drawn on top keep their own clicks.
            .background(TitleBarHandle())
        }


    private static let tabStrip = "tabStrip"
    private static let tabScroll = "tabScroll"

    @ViewBuilder private func tabIcon(_ tab: WorkspaceTab) -> some View {
        switch tab {
        case .document(let doc): FileTypeIcon(url: doc.fileURL)
        case .preview: Image(systemName: "eye")
        case .terminal: Image(systemName: "terminal")
        case .changes: Image(systemName: "arrow.triangle.branch")
        }
    }

    /// Icon-only tab: the title moves to the tooltip; a dot keeps unsaved or attention state visible.
    private func compactLabel(_ tab: WorkspaceTab) -> some View {
        let dot: Bool = switch tab {
        case .document(let doc): doc.dirty
        case .terminal(let terminal): terminal.needsAttention
        default: false
        }
        return Button { workspace.select(tab) } label: {
            tabIcon(tab).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if dot { Circle().fill(Color.accentColor).frame(width: 5, height: 5).padding(7) }
                }
        }
        .buttonStyle(.plain).accessibilityLabel(tab.title)
        .accessibilityValue(dot ? "Modified or needs attention" : "")
    }

    private func tabButton(_ tab: WorkspaceTab, width: CGFloat, compact: Bool, flushLeading: Bool, separator: Bool, slot: @escaping (CGFloat) -> UUID?) -> some View {
        let selected = workspace.selectedTabID == tab.id
        let pinned = workspace.pinnedTabs.contains(tab.id)
        return HStack(spacing: 0) {
            Button { workspace.select(tab) } label: {
                HStack(spacing: 7) {
                    tabIcon(tab)
                    Text(tab.title).lineLimit(1).truncationMode(.middle)
                    if pinned { Image(systemName: "pin.fill").font(.caption2).accessibilityLabel("Pinned") }
                    if case .terminal(let terminal) = tab, terminal.needsAttention {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            .help("Needs your attention").accessibilityLabel("Needs attention")
                    }
                    if case .terminal(let terminal) = tab, let badge = terminal.resultBadge {
                        let failed = (terminal.lastExit ?? 0) != 0
                        Text(badge).font(.caption2).monospacedDigit()
                            .foregroundStyle(failed ? Color(nsColor: Git.Color.removed) : .secondary)
                            .help(failed ? "Last command exited with status \(terminal.lastExit ?? 0)" : "Last command run time")
                            .accessibilityLabel(failed ? "Last command failed, status \(terminal.lastExit ?? 0)" : "Last command took \(badge)")
                    }
                    if case .document(let doc) = tab {
                        if doc.dirty { Circle().frame(width: 5, height: 5).accessibilityLabel("Unsaved changes") }
                        GitBadge(state: workspace.git.state(of: doc.fileURL))
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.leading, 12).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                .opacity(compact ? 0 : 1).overlay { if compact { compactLabel(tab) } }
            if !compact { Button { workspace.close(tab) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 4)
                .accessibilityLabel("Close \(tab.title)") }
        }
        .help(compact ? tab.title : "")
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
            if let target = slot(value.location.x), target != tab.id { withAnimation(.snappy(duration: 0.15)) { _ = workspace.moveTab(tab.id, onto: target) } }
        }.onEnded { _ in NSCursor.arrow.set() })
        .zIndex(selected ? 1 : 0)
    }

    private func resizeHandle(label: String, adjust: @escaping (CGFloat) -> Void) -> some View {
        // Keep the drag target, cursor and keyboard/VoiceOver adjustment, without drawing a grip.
        ResizeCursorRegion(axis: .horizontal, adjust: adjust).frame(width: 8)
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
                    // One slot whether shown or kept warm (its preview tab is open but not focused), so
                    // switching tabs never rebuilds the web view. Hidden = zero width, like the editor above.
                    let shown = showPreview || only
                    if shown || workspace.previewMounted {
                        preview.frame(maxWidth: shown ? .infinity : 0, maxHeight: .infinity)
                            .background(canvasColor).clipped()
                            .opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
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
                        }, language: SourceLanguage.detect(document.fileURL), isActive: !workspace.previewOnly && !workspace.cardCovered && document.id == workspace.documentID, reloadVersion: document.reloadVersion, reveal: document.id == workspace.documentID ? workspace.reveal ?? document.initialReveal : nil,
                                    gitMarks: workspace.git.marks(for: document.fileURL),
                                    caretLine: { line in
                                        guard document.id == workspace.documentID else { return }
                                        workspace.git.loadBlame(file: document.fileURL, line: line, dirty: document.dirty)
                                    }, caretPosition: { line, column in
                                        if document.caret != (line, column) { document.caret = (line, column) }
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

    /// Re-renders in place (the web view's coordinator skips unchanged source), never rebuilds the page.
    private func renderedDiagram(_ source: String, standalone: Bool) -> some View {
        let title = standalone ? "Mermaid" : "Markdown + Mermaid"
        return MarkdownPreview(source: source, diagramOnly: standalone) { error in
            guard workspace.markdownSource == source || workspace.viewerOutput.map({ if case .mermaid(source) = $0 { true } else { false } }) == true,
                  workspace.previewMounted else { return }
            workspace.diagnostics = error ?? ""
            workspace.status = error == nil ? title : "\(title) preview failed"
        }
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
                } else if case .file(let url, let language) = workspace.viewerOutput {
                    FileViewer(url: url, language: language)
                } else if case .drawio(let source) = workspace.viewerOutput {
                    MarkdownPreview(source: source, drawio: true) { error in
                        guard workspace.previewMounted else { return }
                        workspace.diagnostics = error ?? ""
                        workspace.status = error == nil ? "draw.io diagram" : "draw.io preview failed"
                    }
                } else if case .mermaid(let source) = workspace.viewerOutput {
                    renderedDiagram(source, standalone: true)
                } else if let source = workspace.markdownSource {
                    renderedDiagram(source, standalone: false)
                } else {
                    ContentUnavailableView("No preview", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Preview Markdown, Mermaid, draw.io, CSV, Parquet, SQLite, PDF, HTML, SVG, images, audio and video here."))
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

/// Herdr-style workspaces sidebar on the window's left: the traffic lights sit in its top band, then
/// one quiet line per workspace. ⌃⌘S folds it to a rail of letter marks. Recent folders live in the + menu.
struct WorkspaceSidebar: View {
    let host: WorkspaceHost
    @AppStorage(Self.railKey) private var rail = false
    static let railKey = "workspaces.rail"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Window buttons live in this band; empty space drags the window like a title bar.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if !rail { foldButton.padding(.trailing, 6) }
            }
            .frame(height: ShellAppearance.tabStripHeight)
            .background(WorkspaceView.TitleBarHandle())
            ScrollView {
                VStack(spacing: rail ? 6 : 1) {
                    if rail { foldButton.padding(.bottom, 4) }
                    ForEach(Array(host.all.enumerated()), id: \.element.hostID) { index, item in
                        row(item, number: index + 1)
                    }
                    addMenu.frame(maxWidth: .infinity, alignment: rail ? .center : .leading).padding(.top, 4)
                }
                .padding(.horizontal, rail ? 0 : 8).padding(.top, 8).padding(.bottom, 8)
            }
            .scrollIndicators(.never)
        }
        .frame(width: rail ? ShellAppearance.trafficLightInset : 200)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
    }

    private var foldButton: some View {
        Button { rail.toggle() } label: { PaneToggleIcon(edge: .leading, open: !rail) }
            .buttonStyle(WorkspaceIconButtonStyle()).foregroundStyle(.secondary)
            .help(rail ? "Expand workspaces (⌃⌘S)" : "Fold workspaces (⌃⌘S)")
            .accessibilityLabel("Workspaces sidebar")
            .accessibilityValue(rail ? "Folded" : "Expanded")
    }

    private var addMenu: some View { AddWorkspaceMenu(host: host, labelled: !rail) }

    @ViewBuilder private func row(_ item: Workspace, number: Int) -> some View {
        let selected = item === host.active
        let summary = WorkspaceSummary(item)
        Button { host.activate(item) } label: {
            if rail {
                WorkspaceMark(name: summary.name, size: 32, active: selected)
                    .overlay(alignment: .bottomTrailing) { if summary.hasDot { statusDot(summary).offset(x: 2, y: 2) } }
                    .padding(3)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 8) {
                    WorkspaceMark(name: summary.name, size: 20, active: selected)
                    Text(summary.name).font(.system(size: 12.5, weight: selected ? .medium : .regular)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(selected ? .primary : .secondary)
                    Spacer(minLength: 0)
                    if summary.hasDot { statusDot(summary) }
                }
                .padding(.horizontal, 6).frame(height: 28)
                .background(selected ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        // Detail stays one hover away instead of a second line on every row.
        .help([summary.name, summary.detail, number <= 9 ? "⌃⌘\(number)" : nil].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel(summary.accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { WorkspaceMenuItems(host: host, item: item) }
    }

    private func statusDot(_ summary: WorkspaceSummary) -> some View { WorkspaceStatusDot(summary: summary) }
}

/// Where the workspace switcher sits: a vertical sidebar on the left (Herdr), or a strip along the bottom.
enum WorkspacePlacement: String, CaseIterable {
    case sidebar = "Left sidebar", bottom = "Bottom bar"
    static let key = "workspaces.placement"
}

/// One line of workspace chips under the cards; the + menu adds one.
struct WorkspaceBar: View {
    let host: WorkspaceHost

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(host.all.enumerated()), id: \.element.hostID) { index, item in
                    chip(item, number: index + 1)
                }
                AddWorkspaceMenu(host: host, labelled: host.all.count < 2)
            }
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.never)
        .frame(height: 30)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
    }

    @ViewBuilder private func chip(_ item: Workspace, number: Int) -> some View {
        let selected = item === host.active
        let summary = WorkspaceSummary(item)
        Button { host.activate(item) } label: {
            HStack(spacing: 6) {
                WorkspaceMark(name: summary.name, size: 18, active: selected)
                Text(summary.name).font(.system(size: 12, weight: selected ? .medium : .regular)).lineLimit(1)
                    .foregroundStyle(selected ? .primary : .secondary)
                if summary.hasDot { WorkspaceStatusDot(summary: summary) }
            }
            .padding(.leading, 5).padding(.trailing, 9).frame(height: 26)
            .background(selected ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help([summary.name, summary.detail, number <= 9 ? "⌃⌘\(number)" : nil].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel(summary.accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { WorkspaceMenuItems(host: host, item: item) }
    }
}

/// Add a folder, or reopen a recent one that is not open anywhere.
struct AddWorkspaceMenu: View {
    let host: WorkspaceHost
    var labelled = true
    private let recents = RecentStore.shared

    private var recentFolders: [URL] {
        let open = Set(WorkspaceRegistry.shared.all.compactMap { $0.folderURL.map(WorkspaceRegistry.normalized) })
        return recents.folders.filter { !open.contains(WorkspaceRegistry.normalized($0)) }
    }

    var body: some View {
        Menu {
            Button("Open Folder…") { if let folder = chooseFolder() { host.open(folder) } }
            if !recentFolders.isEmpty {
                Section("Recent") {
                    ForEach(recentFolders, id: \.self) { folder in
                        Button(folder.lastPathComponent) { host.open(folder) }.help(folder.path)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 18)
                if labelled { Text("Add workspace").font(.system(size: 12)) }
            }
            .foregroundStyle(.tertiary)
            .padding(.horizontal, labelled ? 6 : 0).frame(height: 26).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(.secondary) // borderless menus otherwise paint their label in the accent colour
        .help("Add workspace").accessibilityLabel("Add workspace")
    }
}

struct WorkspaceMenuItems: View {
    let host: WorkspaceHost
    let item: Workspace
    var body: some View {
        Button("Close Workspace") { Task { await host.close(item) } }
        if let folder = item.folderURL {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(folder.path, forType: .string) }
        }
    }
}

/// Accent: a terminal needs you. Red: a command failed. Grey: unsaved files. VoiceOver reads them from the row label.
struct WorkspaceStatusDot: View {
    let summary: WorkspaceSummary
    var body: some View {
        Circle().fill(summary.attention ? Color.accentColor : summary.failed ? Color(nsColor: Git.Color.removed) : Color.secondary)
            .frame(width: summary.attention ? 7 : 6, height: summary.attention ? 7 : 6)
    }
}

/// Window outline with a side panel that is filled when open and only outlined when closed, so the
/// toggle shows the panel's state as well as which side it is on.
struct PaneToggleIcon: View {
    enum Edge { case leading, trailing }
    let edge: Edge
    let open: Bool

    var body: some View {
        let frame = RoundedRectangle(cornerRadius: 3, style: .continuous)
        ZStack(alignment: edge == .leading ? .leading : .trailing) {
            frame.strokeBorder(lineWidth: 1.25)
            if open {
                UnevenRoundedRectangle(cornerRadii: edge == .leading
                    ? .init(topLeading: 3, bottomLeading: 3) : .init(bottomTrailing: 3, topTrailing: 3), style: .continuous)
                    .frame(width: 6)
            } else {
                Rectangle().frame(width: 1.25).padding(edge == .leading ? .leading : .trailing, 5)
            }
        }
        .frame(width: 17, height: 13)
        .animation(.snappy(duration: 0.15), value: open)
        .accessibilityHidden(true)
    }
}

/// What a workspace row shows. Unnamed (no folder) workspaces take their first terminal's folder, as in Herdr.
@MainActor struct WorkspaceSummary {
    let name: String
    let detail: String
    let dirty: Bool
    let failed: Bool
    let attention: Bool
    var hasDot: Bool { attention || failed || dirty }

    init(_ workspace: Workspace) {
        let terminalFolder = workspace.terminals.tabs.first?.focusedSession.linkBase
        if let folder = workspace.folderURL ?? terminalFolder {
            name = folder.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path ? "~" : folder.lastPathComponent
        } else { name = "Empty" }
        let terminals = workspace.terminals.tabs.count
        let parts = [workspace.git.branchLabel, terminals == 0 ? nil : "\(terminals) terminal\(terminals == 1 ? "" : "s")"].compactMap { $0 }
        detail = parts.isEmpty ? (workspace.folderURL == nil ? "No folder" : "No terminals") : parts.joined(separator: " · ")
        dirty = workspace.documents.contains(where: \.dirty)
        failed = workspace.terminals.tabs.contains { ($0.lastExit ?? 0) != 0 }
        attention = workspace.terminals.tabs.contains(where: \.needsAttention)
    }

    var accessibilityLabel: String {
        [name, detail, attention ? "a terminal needs your attention" : nil, dirty ? "unsaved changes" : nil, failed ? "a terminal command failed" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Frosted glass tile with the workspace's first letter: a blurred, translucent backdrop washed with a
/// colour stable per name. The active one lifts with a soft shadow; the others sit flat and quieter.
struct WorkspaceMark: View {
    let name: String
    let size: CGFloat
    var active = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private static let colors: [Color] = [.blue, .purple, .pink, .red, .indigo, .brown, .teal, .green]
    private var color: Color {
        Self.colors[name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % Self.colors.count]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        let dark = colorScheme == .dark
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(width: size, height: size)
            .background {
                ZStack {
                    // Reduce Transparency: the system makes materials opaque, and the wash stays readable.
                    shape.fill(.ultraThinMaterial)
                    shape.fill(color.opacity(reduceTransparency ? 0.3 : (active ? 0.28 : 0.16)))
                }
            }
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.16 : 0.55), lineWidth: 0.5))
            .shadow(color: .black.opacity(active ? (dark ? 0.45 : 0.18) : 0), radius: active ? size * 0.14 : 0, y: active ? size * 0.06 : 0)
            .animation(.snappy(duration: 0.18), value: active)
            .accessibilityHidden(true)
    }
}

/// Tab widths for the strip. Tabs always fill the room they have: they share it equally down to
/// 96pt; below that the selected tab keeps 160pt with its title and the rest split what is left,
/// icon-only, down to 40pt each; only past that does the strip scroll.
struct TabStripLayout {
    static let minimum: CGFloat = 96, maximum: CGFloat = 200, icon: CGFloat = 40, selectedCompact: CGFloat = 160
    let widths: [CGFloat]
    let compact: Bool
    let available: CGFloat

    init(count: Int, selected: Int?, available: CGFloat) {
        self.available = available
        let fair = available / CGFloat(max(1, count))
        compact = count > 1 && fair < Self.minimum
        guard compact else {
            widths = Array(repeating: min(Self.maximum, available, fair), count: count)
            return
        }
        guard let selected else {
            widths = Array(repeating: max(Self.icon, fair), count: count)
            return
        }
        let chosen = min(Self.selectedCompact, available)
        let rest = max(Self.icon, (available - chosen) / CGFloat(count - 1))
        widths = (0..<count).map { $0 == selected ? chosen : rest }
    }

    var scrolls: Bool { widths.reduce(0, +) > available + 0.5 }

    /// Index of the tab whose slot contains strip-relative `x`, clamped to the ends.
    func slot(at x: CGFloat) -> Int? {
        guard !widths.isEmpty else { return nil }
        var edge: CGFloat = 0
        for (index, width) in widths.enumerated() {
            edge += width
            if x < edge { return index }
        }
        return widths.count - 1
    }

}

private struct TabStripOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Mask that fades the scrolling strip at an edge with more tabs beyond it.
private struct TabStripFade: View {
    let leading: Bool, trailing: Bool
    var body: some View {
        HStack(spacing: 0) {
            if leading { LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 20) }
            Rectangle()
            if trailing { LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20) }
        }
    }
}
