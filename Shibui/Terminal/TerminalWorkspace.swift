import AppKit
import SwiftUI

@MainActor @Observable final class TerminalTab: Identifiable {
    let id = UUID()
    var title: String
    let directory: URL
    fileprivate(set) var session = TerminalSession()
    fileprivate(set) var splitSession: TerminalSession?
    fileprivate(set) var isClosing = false
    private(set) var focusedRight = false
    private(set) var focusRequest = UUID()

    var sessions: [TerminalSession] { [session] + (splitSession.map { [$0] } ?? []) }
    var focusedSession: TerminalSession { focusedRight ? splitSession ?? session : session }

    fileprivate func observeFocus(of pane: TerminalSession) {
        pane.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.didFocus(pane)
        }
    }

    private func didFocus(_ pane: TerminalSession) {
        let right = pane === splitSession
        if focusedRight != right { focusedRight = right }
    }

    func requestFocus(_ pane: TerminalSession) {
        didFocus(pane)
        focusRequest = UUID()
    }

    init(title: String, directory: URL) {
        self.title = title
        self.directory = directory
        observeFocus(of: session)
    }
}

@MainActor @Observable final class TerminalWorkspaceModel {
    var tabs: [TerminalTab] = []
    var selectedID: UUID?
    var visible = false
    var error: String?
    /// Set by the owning workspace: opens a file clicked in terminal output at its line and column.
    @ObservationIgnored var openFile: ((URL, Int, Int) -> Void)?
    var hasRunningSessions: Bool { tabs.contains { $0.sessions.contains(where: \.isRunning) } }
    var selectedTab: TerminalTab? { tabs.first { $0.id == selectedID } }

    func openTerminal(in workspace: Workspace) {
        let directory = workspace.workspaceRoot ?? FileManager.default.homeDirectoryForCurrentUser
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        do {
            try addTerminal(directory: directory, executable: URL(fileURLWithPath: shell), arguments: ["-l"])
        } catch { self.error = error.localizedDescription }
    }

    func addTerminal(directory: URL, executable: URL, arguments: [String]) throws {
        let tab = TerminalTab(title: "Terminal \(tabs.count + 1)", directory: directory)
        tab.session.onOpenFile = openFile
        try tab.session.start(executable: executable, arguments: arguments, directory: directory)
        tabs.append(tab)
        selectedID = tab.id
        visible = true
    }

    func select(_ tab: TerminalTab) {
        selectedID = tab.id
        tab.requestFocus(tab.focusedSession)
    }

    func split(_ tab: TerminalTab) {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        do { try addSplit(to: tab, executable: URL(fileURLWithPath: shell), arguments: ["-l"]) }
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

    func addSplit(to tab: TerminalTab, executable: URL, arguments: [String]) throws {
        guard tabs.contains(where: { $0 === tab }), !tab.isClosing, tab.splitSession == nil else { return }
        let session = TerminalSession()
        session.onOpenFile = openFile
        try session.start(executable: executable, arguments: arguments, directory: tab.directory)
        tab.observeFocus(of: session)
        tab.splitSession = session
        selectedID = tab.id
        tab.requestFocus(session)
    }

    func confirmStop() -> Bool {
        guard hasRunningSessions else { return true }
        let alert = NSAlert()
        alert.messageText = "Close running terminals?"
        alert.informativeText = "Running commands will be interrupted. Background processes started from these terminals may keep running."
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
        guard let right = tab.splitSession else { return await close(tab, confirmed: confirmed) }
        guard !tab.isClosing else { return false }
        tab.isClosing = true
        defer { tab.isClosing = false }
        if !confirmed && pane.isRunning && !confirmClose("this terminal pane") { return false }
        guard await stop(pane) else { return false }
        if pane === tab.session { tab.session = right }
        tab.splitSession = nil
        tab.requestFocus(tab.session)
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
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ThemePalette { ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            if let tab = model.selectedTab {
                HStack(spacing: 6) {
                    Label(tab.title, systemImage: "terminal").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .onTapGesture(count: 2) { model.rename(tab) }
                        .contextMenu {
                            Button("Rename…") { model.rename(tab) }
                            Button("Close") { workspace.close(.terminal(tab)) }
                        }
                    Spacer()
                    Button { model.split(tab) } label: { Image(systemName: "rectangle.split.2x1") }
                        .help("Split terminal side by side").accessibilityLabel("Split terminal")
                        .disabled(tab.splitSession != nil || tab.isClosing)
                }
                .buttonStyle(WorkspaceIconButtonStyle()).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 32)
            }
            Divider()
            if let tab = model.selectedTab {
                Group {
                    if let right = tab.splitSession {
                        HSplitView {
                            pane(tab.session, in: tab, title: "Left")
                            pane(right, in: tab, title: "Right")
                        }
                    } else {
                        pane(tab.session, in: tab, title: nil)
                    }
                }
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
                    Text("No terminal open").foregroundStyle(.secondary)
                    Button("New Terminal") { workspace.openTerminal() }.controlSize(.small)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color(nsColor: ThemePalette.color(palette.text)))
        .alert("Terminal", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private func pane(_ session: TerminalSession, in tab: TerminalTab, title: String?) -> some View {
        VStack(spacing: 0) {
            if let title {
                HStack(spacing: 6) {
                    Button { tab.requestFocus(session) } label: {
                        Label(title, systemImage: tab.focusedSession === session ? "circle.inset.filled" : "circle")
                            .font(.caption).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Focus \(title.lowercased()) terminal pane")
                        .accessibilityAddTraits(tab.focusedSession === session ? .isSelected : [])
                    Button { Task { _ = await model.closePane(session, in: tab) } } label: {
                        Image(systemName: "xmark").font(.caption2).frame(width: 22, height: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close \(title.lowercased()) terminal pane")
                }.foregroundStyle(.secondary).padding(.horizontal, TerminalPane.horizontalInset)
            }
            if session.isRunning {
                TerminalPane(session: session)
                    .padding(.horizontal, TerminalPane.horizontalInset)
                    .padding(.vertical, TerminalPane.verticalInset)
            } else {
                VStack(spacing: 8) {
                    Text(session.error ?? session.status).foregroundStyle(.secondary)
                    Button("Restart Shell") { model.restart(session, in: tab) }.controlSize(.small)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(minWidth: 100, maxWidth: .infinity, maxHeight: .infinity)
    }
}
