import AppKit
import SwiftUI
import SwiftTerm

enum SplitDirection: String, CaseIterable, Identifiable {
    case left, right, up, down
    var id: Self { self }
    var isHorizontal: Bool { self == .left || self == .right }
    var label: String { rawValue.capitalized }
    var firstTitle: String { self == .left || self == .up ? "Right" : "Left" }
    var secondTitle: String { self == .left || self == .up ? "Left" : "Right" }
}

@MainActor @Observable final class TerminalTab: Identifiable {
    let id = UUID()
    /// The user's name for the tab (Rename…) wins over the shell's title, which wins over "Terminal N".
    var customTitle: String?
    var shellTitle: String?
    let defaultTitle: String
    var title: String {
        get { customTitle ?? shellTitle ?? defaultTitle }
        set { customTitle = newValue }
    }
    /// Exit status of the last finished command (OSC 133;D) or of an exited pane; nil while unknown.
    var lastExit: Int32?
    /// Run time of that command, when the shell marked its start (OSC 133;C).
    var lastDuration: Duration?
    /// Tab badge: "✘ 1", "12s" or "✘ 1 · 12s"; durations under 2 s are not shown.
    var resultBadge: String? {
        let failed = lastExit.flatMap { $0 == 0 ? nil : "✘ \($0)" }
        let took = lastDuration.flatMap { $0 < .seconds(2) ? nil : Self.format($0) }
        let parts = [failed, took].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    static func format(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        if seconds < 60 { return seconds < 10 ? String(format: "%.1fs", seconds) : "\(Int(seconds))s" }
        let minutes = Int(seconds) / 60
        return minutes < 60 ? "\(minutes)m \(Int(seconds) % 60)s" : "\(minutes / 60)h \(minutes % 60)m"
    }
    /// Most urgent OSC 7501 state across this tab's panes; nil when no program reports one.
    private(set) var programState: TerminalProgramStatusState?
    /// A pane rang the bell, posted a notification, or its agent became blocked/done/error while you were
    /// looking elsewhere. Cleared when you look at the tab.
    // ponytail: event-based, so an agent still blocked after you glanced at it shows no dot; derive it from
    // programState too if that turns out to matter.
    var needsAttention = false
    fileprivate var onAttention: ((Bool) -> Void)?
    let directory: URL
    fileprivate(set) var session = TerminalSession()
    fileprivate(set) var splits: [(session: TerminalSession, direction: SplitDirection, target: TerminalSession)] = []
    fileprivate(set) var isClosing = false
    private(set) var focusedIndex = 0
    private(set) var focusRequest = UUID()
    fileprivate(set) var splitFractions: [ObjectIdentifier: CGFloat] = [:]

    var sessions: [TerminalSession] { [session] + splits.map(\.session) }
    var focusedSession: TerminalSession { sessions[min(focusedIndex, sessions.count - 1)] }

    fileprivate func observeFocus(of pane: TerminalSession) {
        pane.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.didFocus(pane)
        }
        pane.onTitle = { [weak self, weak pane] title in
            guard let self, pane === self.focusedSession else { return }
            self.shellTitle = title
        }
        pane.onCommandFinished = { [weak self] code, took in self?.lastExit = code; self?.lastDuration = took }
        pane.onExit = { [weak self] code in self?.lastExit = code; self?.lastDuration = nil }
        pane.onAttention = { [weak self] bell in self?.onAttention?(bell) }
        pane.onProgramState = { [weak self] in
            guard let self else { return }
            programState = sessions.compactMap(\.programState).max { TerminalSession.urgency($0) < TerminalSession.urgency($1) }
        }
    }

    private func didFocus(_ pane: TerminalSession) {
        let index = sessions.firstIndex(where: { $0 === pane }) ?? 0
        if focusedIndex != index { focusedIndex = index }
        if needsAttention { needsAttention = false }
    }

    func requestFocus(_ pane: TerminalSession) {
        didFocus(pane)
        focusRequest = UUID()
    }

    fileprivate func promoteSplit(over pane: TerminalSession) -> Bool {
        guard pane === session, let index = splits.firstIndex(where: { $0.target === pane }) else { return false }
        let promoted = splits.remove(at: index).session
        session = promoted
        splits = splits.map { split in
            (session: split.session, direction: split.direction, target: split.target === pane ? promoted : split.target)
        }
        focusedIndex = 0
        observeFocus(of: promoted)
        return true
    }

    init(title: String, directory: URL) {
        self.defaultTitle = title
        self.directory = directory
        observeFocus(of: session)
    }
}

@MainActor @Observable final class TerminalWorkspaceModel {
    var tabs: [TerminalTab] = []
    var selectedID: UUID?
    var visible = false
    var error: String?
    /// Set by the owning workspace: whether the tab is on screen in the key window right now.
    @ObservationIgnored var isShown: (TerminalTab) -> Bool = { _ in false }
    static let attentionSoundKey = "terminal.attentionSound"
    @ObservationIgnored var playAttentionSound: () -> Void = {
        if UserDefaults.standard.object(forKey: TerminalWorkspaceModel.attentionSoundKey) as? Bool ?? true { NSSound(named: "Glass")?.play() }
    }

    /// On screen: a bell beeps as in any terminal and nothing else happens. Elsewhere: one sound and a dot
    /// until you look, however many more bells or reports follow.
    func raiseAttention(_ tab: TerminalTab, bell: Bool) {
        if isShown(tab) { if bell { NSSound.beep() }; return }
        guard !tab.needsAttention else { return }
        tab.needsAttention = true
        playAttentionSound()
    }

    /// Set by the owning workspace: opens a file clicked in terminal output at its line and column.
    @ObservationIgnored var openFile: ((URL, Int, Int) -> Void)?
    var hasRunningSessions: Bool { tabs.contains { $0.sessions.contains(where: \.isRunning) } }
    var selectedTab: TerminalTab? { tabs.first { $0.id == selectedID } }

    func openTerminal(in workspace: Workspace, at directory: URL? = nil) {
        let directory = directory ?? workspace.workspaceRoot ?? FileManager.default.homeDirectoryForCurrentUser
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        do {
            try addTerminal(directory: directory, executable: URL(fileURLWithPath: shell), arguments: ["-l"])
        } catch { self.error = error.localizedDescription }
    }

    func addTerminal(directory: URL, executable: URL, arguments: [String]) throws {
        let tab = TerminalTab(title: "Terminal \(tabs.count + 1)", directory: directory)
        tab.session.onOpenFile = openFile
        tab.onAttention = { [weak self, weak tab] bell in if let self, let tab { self.raiseAttention(tab, bell: bell) } }
        try tab.session.start(executable: executable, arguments: arguments, directory: directory)
        tabs.append(tab)
        selectedID = tab.id
        visible = true
    }

    func select(_ tab: TerminalTab) {
        selectedID = tab.id
        tab.needsAttention = false
        tab.requestFocus(tab.focusedSession)
    }

    func split(_ tab: TerminalTab, direction: SplitDirection = .right) {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        do { try addSplit(to: tab, executable: URL(fileURLWithPath: shell), arguments: ["-l"], direction: direction) }
        catch { self.error = error.localizedDescription }
    }

    func restart(_ pane: TerminalSession, in tab: TerminalTab) {
        guard tabs.contains(where: { $0 === tab }), !tab.isClosing, !pane.isRunning,
              tab.sessions.contains(where: { $0 === pane }) else { return }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        do {
            try pane.start(executable: URL(fileURLWithPath: shell), arguments: ["-l"], directory: tab.directory)
            tab.requestFocus(pane)
        } catch { self.error = error.localizedDescription }
    }

    func addSplit(to tab: TerminalTab, executable: URL, arguments: [String], direction: SplitDirection = .right) throws {
        guard tabs.contains(where: { $0 === tab }), !tab.isClosing else { return }
        let session = TerminalSession()
        session.onOpenFile = openFile
        let directory = tab.sessions.first?.linkBase ?? tab.directory
        try session.start(executable: executable, arguments: arguments, directory: directory)
        session.linkBase = directory
        tab.observeFocus(of: session)
        tab.splits.append((session: session, direction: direction, target: tab.focusedSession))
        selectedID = tab.id
        tab.requestFocus(session)
    }

    func confirmStop() -> Bool {
        guard hasRunningSessions else { return true }
        let alert = NSAlert()
        let running = tabs.filter { $0.sessions.contains(where: \.isRunning) }.map(\.title)
        alert.messageText = running.count == 1 ? "Close running terminal?" : "Close \(running.count) running terminals?"
        alert.informativeText = "This stops: " + running.joined(separator: ", ")
            + ".\nRunning commands will be interrupted. Background processes started from these terminals may keep running."
        alert.addButton(withTitle: "Close Terminals")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmClose(_ title: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Close \(title)?"
        alert.informativeText = "Running commands will be interrupted. Detached processes may survive."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func stop(_ session: TerminalSession) async -> Bool {
        do { try await session.stop() }
        catch {
            let alert = NSAlert()
            alert.messageText = "The terminal did not stop"
            alert.informativeText = error.localizedDescription + "\nClose it anyway? Its process may keep running."
            alert.addButton(withTitle: "Keep Terminal")
            alert.addButton(withTitle: "Close Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        session.disconnect()
        return true
    }

    func closePane(_ pane: TerminalSession, in tab: TerminalTab, confirmed: Bool = false) async -> Bool {
        guard tabs.contains(where: { $0 === tab }), tab.sessions.contains(where: { $0 === pane }) else { return true }
        guard let index = tab.sessions.firstIndex(where: { $0 === pane }) else { return true }
        if index == 0 {
            guard !tab.splits.isEmpty else { return await close(tab, confirmed: confirmed) }
            guard !tab.isClosing else { return false }
            tab.isClosing = true
            defer { tab.isClosing = false }
            if !confirmed && pane.isRunning && !confirmClose("this terminal pane") { return false }
            guard await stop(pane), tab.promoteSplit(over: pane) else { return false }
            tab.requestFocus(tab.session)
            return true
        }
        guard !tab.isClosing else { return false }
        tab.isClosing = true
        defer { tab.isClosing = false }
        if !confirmed && pane.isRunning && !confirmClose("this terminal pane") { return false }
        guard await stop(pane) else { return false }
        let removed = tab.splits.remove(at: index - 1)
        tab.splitFractions.removeValue(forKey: ObjectIdentifier(removed.session))
        tab.requestFocus(tab.focusedSession)
        return true
    }

    func close(_ tab: TerminalTab, confirmed: Bool = false) async -> Bool {
        guard tabs.contains(where: { $0 === tab }) else { return true }
        guard !tab.isClosing else { return false }
        tab.isClosing = true
        defer { tab.isClosing = false }
        if !confirmed && tab.sessions.contains(where: \.isRunning) && !confirmClose(tab.title) { return false }
        for pane in tab.sessions {
            guard await stop(pane) else { return false }
        }
        tabs.removeAll { $0 === tab }
        if selectedID == tab.id {
            selectedID = tabs.last?.id
            if let selectedTab { selectedTab.requestFocus(selectedTab.focusedSession) }
        }
        if tabs.isEmpty { visible = false }
        return true
    }

    func closeAll() async -> Bool {
        for tab in tabs {
            if !(await close(tab, confirmed: true)) { return false }
        }
        return true
    }

    func rename(_ tab: TerminalTab) {
        let alert = NSAlert()
        alert.messageText = "Rename terminal"
        let field = NSTextField(string: tab.title)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { tab.title = name }
        }
    }
}

struct TerminalWorkspacePane: View {
    @Bindable var model: TerminalWorkspaceModel
    let workspace: Workspace
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("terminal.inactivePaneDim") private var inactivePaneDim = true
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ThemePalette { ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            if let tab = model.selectedTab {
                paneTree(tab, splits: tab.splits)
                // Keep the terminal subtree stable across split/close mutations. Replacing the
                // whole group invalidates AppKit-hosted PTY views before SwiftTerm can repaint.
                .id(tab.id)
                .task(id: tab.focusRequest) {
                    await Task.yield()
                    guard !Task.isCancelled, model.selectedTab === tab, model.visible,
                          let view = tab.focusedSession.terminalView else { return }
                    view.window?.makeFirstResponder(view)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "terminal").font(.title2).foregroundStyle(.secondary)

                    Text("No terminal open").foregroundStyle(.secondary)

                    Button("New Terminal") { workspace.openTerminal() }.controlSize(.small)

                        .keyboardShortcut("t", modifiers: [.command])

                    Text("Open a shell to run commands in this workspace.").font(.caption).foregroundStyle(.tertiary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color(nsColor: ThemePalette.color(palette.text)))
        .alert("Terminal", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    /// Lays out each new pane beside the pane that had focus when it was created.
private func paneTree(_ tab: TerminalTab, splits: [(session: TerminalSession, direction: SplitDirection, target: TerminalSession)]) -> some View {
    func render(_ session: TerminalSession, _ remaining: ArraySlice<(session: TerminalSession, direction: SplitDirection, target: TerminalSession)>) -> AnyView {
        guard let split = remaining.first(where: { $0.target === session }) else { return AnyView(pane(session, in: tab, title: session === tab.session ? nil : "Split")) }
        var next = remaining
        if let index = next.firstIndex(where: { $0.session === split.session }) { next.remove(at: index) }
        let parent = pane(session, in: tab, title: session === tab.session ? nil : "Split")
        let leaf = render(split.session, next)
        let first = split.direction == .left || split.direction == .up ? leaf : AnyView(parent)
        let second = split.direction == .left || split.direction == .up ? AnyView(parent) : leaf
        return AnyView(TerminalSplitContainer(tab: tab, splitID: ObjectIdentifier(split.session), direction: split.direction, first: first, second: second))
    }
    return render(tab.session, splits[...])
}

private func pane(_ session: TerminalSession, in tab: TerminalTab, title: String?) -> some View {
        VStack(spacing: 0) {

            if session.isRunning {
                TerminalPane(session: session, contextMenuItems: {
                    let actions = TerminalMenuActions(
                        splitRight: { model.split(tab, direction: .right) },
                        splitLeft: { model.split(tab, direction: .left) },
                        splitUp: { model.split(tab, direction: .up) },
                        splitDown: { model.split(tab, direction: .down) })
                    let items: [(String, Selector)] = [
                        ("Split Right", #selector(TerminalMenuActions.splitRightAction)),
                        ("Split Left", #selector(TerminalMenuActions.splitLeftAction)),
                        ("Split Up", #selector(TerminalMenuActions.splitUpAction)),
                        ("Split Down", #selector(TerminalMenuActions.splitDownAction))
                    ]
                    return items.map { title, action in
                        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                        item.target = actions
                        item.representedObject = actions // target is weak; this keeps the actions alive
                        return item
                    }
                })
                    .padding(.horizontal, TerminalPane.horizontalInset)
                    .padding(.vertical, TerminalPane.verticalInset)

            } else {
                VStack(spacing: 8) {
                    Text(session.error ?? session.status).foregroundStyle(.secondary)
                    Button("Restart Shell") { model.restart(session, in: tab) }.controlSize(.small)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 100, maxWidth: .infinity, maxHeight: .infinity)
        .opacity(inactivePaneDim && tab.focusedSession !== session ? 0.72 : 1)
    }
}

private struct TerminalSplitContainer: View {
    let tab: TerminalTab
    let splitID: ObjectIdentifier
    let direction: SplitDirection
    let first: AnyView
    let second: AnyView
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let total = direction.isHorizontal ? geometry.size.width : geometry.size.height
            let fraction = tab.splitFractions[splitID] ?? 0.5
            if direction.isHorizontal {
                HStack(spacing: 0) {
                    first.frame(width: geometry.size.width * fraction)
                    divider(total: total, fraction: fraction)
                    second.frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    first.frame(height: geometry.size.height * fraction)
                    divider(total: total, fraction: fraction)
                    second.frame(maxHeight: .infinity)
                }
            }
        }
    }

    static func clamped(_ fraction: CGFloat) -> CGFloat { min(0.8, max(0.2, fraction)) }

    /// Live resize: the terminals coalesce reflow per frame while the divider is held.
    private func divider(total: CGFloat, fraction: CGFloat) -> some View {
        TerminalDivider(axis: direction.isHorizontal ? .horizontal : .vertical,
                        drag: { offset in
                            let start = dragStart ?? fraction
                            dragStart = start
                            tab.splitFractions[splitID] = Self.clamped(start + offset / max(total, 1))
                        },
                        ended: { _ in dragStart = nil })
            .frame(width: direction.isHorizontal ? 8 : nil, height: direction.isHorizontal ? nil : 8)
            .overlay { Divider().allowsHitTesting(false) }
            .accessibilityElement()
            .accessibilityLabel("Resize terminal split")
            .accessibilityValue("\(Int(fraction * 100)) percent")
            .accessibilityAdjustableAction { change in
                let step: CGFloat = change == .increment ? 0.05 : change == .decrement ? -0.05 : 0
                tab.splitFractions[splitID] = Self.clamped(fraction + step)
            }
    }
}

/// AppKit divider: owns the press, so the resize cursor holds for the whole drag.
private struct TerminalDivider: NSViewRepresentable {
    let axis: ResizeCursorAxis
    let drag: (CGFloat) -> Void
    let ended: (CGFloat) -> Void
    func makeNSView(context: Context) -> ResizeCursorRegion.CursorView { ResizeCursorRegion.CursorView() }
    func updateNSView(_ view: ResizeCursorRegion.CursorView, context: Context) {
        if view.axis != axis { view.axis = axis; view.window?.invalidateCursorRects(for: view) }
        view.drag = drag
        view.dragEnded = ended
    }
}
