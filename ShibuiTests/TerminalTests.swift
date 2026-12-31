import AppKit
import SwiftUI
import SwiftTerm
import Testing
@testable import Shibui

@Suite(.serialized)
@MainActor
struct TerminalTests {
    var directory: URL { FileManager.default.temporaryDirectory }
    func waitForExit(_ session: TerminalSession) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while session.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!session.isRunning)
    }
    @Test func terminalSharesWorkspaceInsetsAtBothWindowSizes() async throws {
        let workspace = Workspace()
        workspace.folderURL = directory
        try workspace.terminals.addTerminal(directory: directory, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        let tab = try #require(workspace.terminals.selectedTab)
        let terminal = try #require(tab.session.terminalView)
        let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 800), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        for size in [NSSize(width: 900, height: 560), NSSize(width: 1250, height: 800)] {
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let frame = terminal.convert(terminal.bounds, to: host)
            #expect(abs(frame.minX - (8 + TerminalPane.horizontalInset)) < 2)
            #expect(abs(frame.maxX - (size.width - 228 - TerminalPane.horizontalInset)) < 2)
            #expect(frame.height >= 80)
            #expect(frame.minY >= 0 && frame.maxY <= host.bounds.height)
            if let directory = ProcessInfo.processInfo.environment["SWIFTER_WORKSPACE_CAPTURE"] {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("workspace-\(Int(size.width)).png"))
            }
        }
        try await tab.session.stop()
        window.close()
    }
    @Test func terminalUsesWorkspaceThemeAndEditorTypography() async throws {
        let suite = "Shibui.TerminalAppearance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(17.0, forKey: "editor.size")
        let session = TerminalSession()
        try session.start(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], directory: directory)
        let terminal = try #require(session.terminalView as? LocalProcessTerminalView)
        for theme in ThemeStore.shared.themes {
            defaults.set(theme.name, forKey: "editor.theme")
            for dark in [false, true] {
                let host = NSHostingView(rootView: TerminalPane(session: session)
                    .defaultAppStorage(defaults).environment(\.colorScheme, dark ? .dark : .light))
                host.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
                let palette = theme.palette(dark: dark)
                #expect(terminal.nativeBackgroundColor == ThemePalette.color(palette.editor))
                #expect(terminal.nativeForegroundColor == ThemePalette.color(palette.text))
                #expect(terminal.caretColor == ThemePalette.color(palette.accent))
                #expect(terminal.minimumContrastRatio == 4.5)
                #expect(terminal.font.pointSize == 17)
                #expect(session.terminalView === terminal)
            }
        }
        try await session.stop()
    }
    @Test func splitPanesRouteInputAndSurviveClosingOneSide() async throws {
        let model = TerminalWorkspaceModel()
        let fixture = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let cmd = "IFS= read -r line && printf '%s' \"$line\" > \"$1\"; exec /bin/sleep 15"
        let shell = URL(fileURLWithPath: "/bin/sh")
        try model.addTerminal(directory: fixture, executable: shell, arguments: ["-c", cmd, "sh", "left"])
        let tab = try #require(model.selectedTab)
        let left = tab.session
        try model.addSplit(to: tab, executable: shell, arguments: ["-c", cmd, "sh", "right"])
        let right = try #require(tab.splits.last?.session)
        let leftPTY = try #require(left.terminalView as? LocalProcessTerminalView)
        let rightPTY = try #require(right.terminalView as? LocalProcessTerminalView)
        #expect(leftPTY !== rightPTY)
        #expect(tab.focusedSession === right)
        #expect(model.tabs.count == 1)
        let host = NSHostingView(rootView: TerminalWorkspacePane(model: model, workspace: Workspace()))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 380), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let leftFrame = leftPTY.convert(leftPTY.bounds, to: host)
        let rightFrame = rightPTY.convert(rightPTY.bounds, to: host)
        #expect(leftFrame.width > 100 && rightFrame.width > 100 && leftFrame.maxX < rightFrame.minX)
        #expect(window.makeFirstResponder(leftPTY))
        #expect(tab.focusedSession === left)
        #expect(window.makeFirstResponder(rightPTY))
        #expect(tab.focusedSession === right)
        leftPTY.send(source: leftPTY, data: Array("from-left\n".utf8)[...])
        rightPTY.send(source: rightPTY, data: Array("from-right\n".utf8)[...])
        model.visible = false
        let deadline = ContinuousClock.now + .seconds(3)
        let readOutput = { (name: String) in try? String(contentsOf: fixture.appendingPathComponent(name), encoding: .utf8) }
        while (readOutput("left") == nil || readOutput("right") == nil) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(readOutput("left") == "from-left")
        #expect(readOutput("right") == "from-right")
        #expect(await model.closePane(left, in: tab, confirmed: true))
        #expect(tab.splits.isEmpty && tab.session === right && tab.focusedSession === right)
        #expect(right.terminalView === rightPTY && right.isRunning && !left.isRunning)
        #expect(await model.closeAll())
        #expect(!right.isRunning && !model.visible)
    }

    @Test func cmdWClosesFocusedPaneAndTabCloseClosesAllPanes() async throws {
        let workspace = Workspace()
        let fixture = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let model = workspace.terminals
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        try model.addTerminal(directory: fixture, executable: sleep, arguments: ["30"])
        let tab = try #require(model.selectedTab)
        workspace.select(tab)
        let first = tab.session
        try model.addSplit(to: tab, executable: sleep, arguments: ["30"], direction: .right)
        try model.addSplit(to: tab, executable: sleep, arguments: ["30"], direction: .right)
        let focused = try #require(tab.splits.last?.session)
        tab.requestFocus(focused)
        // cmd+w closes only the focused pane; the tab stays.
        #expect(await workspace.closeFocusedPane(tab, confirmed: true))
        #expect(!focused.isRunning && first.isRunning && tab.splits.count == 1 && workspace.tabs.count == 1)
        // The tab's close button closes every remaining pane with one confirmation.
        let second = try #require(tab.splits.last?.session)
        #expect(await workspace.closeTerminalTab(tab, confirmed: true))
        #expect(model.tabs.isEmpty && workspace.tabs.isEmpty && !model.visible)
        #expect(!first.isRunning && !second.isRunning)
        // cmd+w on a single-pane tab closes the tab.
        try model.addTerminal(directory: fixture, executable: sleep, arguments: ["30"])
        let solo = try #require(model.selectedTab)
        workspace.select(solo)
        #expect(await workspace.closeFocusedPane(solo, confirmed: true))
        #expect(model.tabs.isEmpty && workspace.tabs.isEmpty)
    }

    @Test func controlTabCyclesTabsAndWraps() async throws {
        let workspace = Workspace()
        let model = workspace.terminals
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        for _ in 0..<3 { try model.addTerminal(directory: directory, executable: sleep, arguments: ["30"]); workspace.select(try #require(model.selectedTab)) }
        let ids = workspace.tabs.map(\.id)
        #expect(ids.count == 3 && workspace.selectedTabID == ids[2])
        workspace.cycleTab(by: 1); #expect(workspace.selectedTabID == ids[0])
        workspace.cycleTab(by: 1); #expect(workspace.selectedTabID == ids[1])
        workspace.cycleTab(by: -1); workspace.cycleTab(by: -1); #expect(workspace.selectedTabID == ids[2])
        #expect(await model.closeAll())
    }

    @Test func unifiedTabsPreserveSelectionAcrossMovesAndPins() async throws {
        let workspace = Workspace()
        workspace.newDocument()
        let first = try #require(workspace.currentDocument)
        let model = workspace.terminals
        model.tabs = [TerminalTab(title: "Terminal", directory: directory)]
        let terminal = model.tabs[0]
        workspace.select(terminal)
        #expect(workspace.selectedTabID == terminal.id)
        workspace.newDocument()
        let second = try #require(workspace.currentDocument)
        workspace.togglePin(terminal.id)
        #expect(workspace.tabs.first?.id == terminal.id)
        #expect(!workspace.moveTab(second.id, onto: terminal.id))
        #expect(workspace.moveTab(second.id, onto: first.id))
        #expect(workspace.tabs.map(\.id) == [terminal.id, second.id, first.id])
        #expect(workspace.selectedTabID == second.id)
        workspace.select(terminal)
        workspace.select(second)
        #expect(!model.visible && workspace.selectedTabID == second.id)
        #expect(await workspace.closeTerminal(terminal))
        #expect(workspace.pinnedTabs.isEmpty && workspace.tabs.count == 2)
    }

    @Test func tabsAreIndependentAndSurviveHiding() async throws {
        let model = TerminalWorkspaceModel()
        try model.addTerminal(directory: directory, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"])
        let first = try #require(model.selectedTab)
        try model.addTerminal(directory: directory, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"])
        let second = try #require(model.selectedTab)
        #expect(first.id != second.id)
        model.visible = false
        #expect(first.session.isRunning && second.session.isRunning)
        first.title = "Renamed"
        model.selectedID = first.id
        #expect(model.selectedTab?.title == "Renamed")
        #expect(!model.visible)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await model.close(first, confirmed: true))
        #expect(model.tabs.count == 1)
        #expect(second.session.isRunning)
        #expect(await model.closeAll())
        #expect(model.tabs.isEmpty)
    }

    @Test func echoExitsAndDiscardsTerminal() async throws {
        let session = TerminalSession()
        var callbacks = 0
        session.onExit = { code in
            #expect(code == 0)
            #expect(session.terminalView == nil)
            callbacks += 1
        }
        try session.start(executable: URL(fileURLWithPath: "/bin/echo"),
                          arguments: ["fixture; $(not-a-command)", "'quoted'"], directory: directory)
        #expect(session.isRunning)
        #expect(session.terminalView != nil)
        try await waitForExit(session)
        #expect(session.exitCode == 0)
        #expect(session.error == nil)
        #expect(callbacks == 1)
        session.onExit = nil
    }

    @Test func missingDirectoryNeverLaunches() throws {
        let session = TerminalSession()
        let missing = directory.appendingPathComponent("missing-\(UUID().uuidString)")
        #expect(throws: TerminalError.self) {
            try session.start(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                              arguments: ["fixture"], directory: missing)
        }
        #expect(!session.isRunning)
        #expect(session.terminalView == nil)
    }

    @Test func rejectsNULBeforeLaunching() {
        let session = TerminalSession()
        #expect(throws: TerminalError.self) {
            try session.start(executable: URL(fileURLWithPath: "/bin/echo"),
                              arguments: ["bad\0argument"], directory: directory)
        }
        #expect(session.terminalView == nil)
    }

    @Test func stopIsBoundedAndRejectsConcurrentLaunch() async throws {
        let session = TerminalSession()
        try session.start(executable: URL(fileURLWithPath: "/bin/sleep"),
                          arguments: ["30"], directory: directory)
        #expect(throws: TerminalError.self) {
            try session.start(executable: URL(fileURLWithPath: "/bin/echo"),
                              arguments: [], directory: directory)
        }
        try await Task.sleep(for: .milliseconds(150))
        let began = ContinuousClock.now
        try await session.stop()
        #expect(ContinuousClock.now - began < .seconds(4))
        #expect(!session.isRunning)
        #expect(session.terminalView == nil)
        try await session.stop()
    }
}

extension TerminalTests {
    /// Regression: closing one split pane made SwiftUI replace the surviving pane's container, and the
    /// old container's dismantle then detached the live PTY view from the window, leaving it blank until
    /// the next update (e.g. selecting the tab).
    @Test func survivingPaneFillsItsContainerImmediatelyAfterClosingASplit() async throws {
        let model = TerminalWorkspaceModel()
        let fixture = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let shell = URL(fileURLWithPath: "/bin/sh")
        let script = ["-c", "printf 'visible-after-close\\n'; exec /bin/sleep 15", "sh"]
        try model.addTerminal(directory: fixture, executable: shell, arguments: script)
        let tab = try #require(model.selectedTab)
        try model.addSplit(to: tab, executable: shell, arguments: script)
        let left = tab.session
        let right = try #require(tab.splits.last?.session)
        let rightPTY = try #require(right.terminalView as? LocalProcessTerminalView)
        let host = NSHostingView(rootView: TerminalWorkspacePane(model: model, workspace: Workspace()))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 380), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        #expect(await model.closePane(left, in: tab, confirmed: true))
        // No extra layout pass from the test: the fix must not rely on a later trigger.
        try await Task.sleep(for: .milliseconds(250))
        let frame = rightPTY.convert(rightPTY.bounds, to: host)
        let hostSize = host.bounds.size
        #expect(rightPTY.window === window)
        #expect(!rightPTY.isHiddenOrHasHiddenAncestor)
        #expect(frame.width > hostSize.width - 2 * TerminalPane.horizontalInset - 40,
                "surviving terminal is \(frame.width) wide in a \(hostSize.width) window")
        #expect(frame.height > 150, "surviving terminal is \(frame.height) tall")
        // The text itself must be painted, not just the frame sized.
        #expect(inkPixels(in: rightPTY) > 20, "surviving terminal painted no text right after the split closed")
    }

    /// Count of pixels that differ clearly from the view's background colour.
    func inkPixels(in view: NSView) -> Int {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return -1 }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let background = bitmap.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB) else { return -1 }
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(c.redComponent - background.redComponent) + abs(c.greenComponent - background.greenComponent) + abs(c.blueComponent - background.blueComponent) > 0.6 { count += 1 }
            }
        }
        return count
    }
}

@Test @MainActor func rightClickMenuOnTerminalSplitsThePane() async throws {
    let model = TerminalWorkspaceModel()
    try model.addTerminal(directory: FileManager.default.temporaryDirectory, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
    let tab = try #require(model.selectedTab)
    let host = NSHostingView(rootView: TerminalWorkspacePane(model: model, workspace: Workspace()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(200))
    let terminal = try #require(tab.session.terminalView)
    let click = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: terminal.convert(NSPoint(x: 20, y: 20), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    let menu = try #require(terminal.menu(for: click))
    #expect(menu.items.prefix(4).map(\.title) == ["Split Right", "Split Left", "Split Up", "Split Down"])
    let split = try #require(menu.items.first)
    _ = NSApp.sendAction(try #require(split.action), to: split.target, from: split)
    #expect(tab.splits.count == 1 && tab.splits.first?.direction == .right)
    _ = await model.closeAll()
}

@Test @MainActor func shellTitleExitStatusAndShibuiCommandReachTheTab() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("notes.txt")
    try "a\nb\nc\n".write(to: file, atomically: true, encoding: .utf8)
    let model = TerminalWorkspaceModel()
    var opened: (URL, Int, Int)?
    model.openFile = { opened = ($0, $1, $2) }
    // Forged request with the wrong token is ignored; the helper's request is honoured.
    let script = #"printf '\033]7717;forged;/etc/hosts\007'; shibui notes.txt:2:3; printf '\033]2;build: make\007'; printf '\033]133;C\007'; sleep 0.2; printf '\033]133;D;3\007'; sleep 30"#
    try model.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
    let tab = try #require(model.selectedTab)
    #expect(tab.title == "Terminal 1")
    let deadline = ContinuousClock.now + .seconds(5)
    while (opened == nil || tab.lastExit == nil || tab.shellTitle == nil) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(opened?.0.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() && opened?.1 == 2 && opened?.2 == 3, "\(String(describing: opened))")
    #expect(tab.title == "build: make")
    #expect(tab.lastExit == 3)
    // Parse timing of an off-screen PTY is batched, so only presence is checked here.
    #expect(tab.lastDuration != nil && tab.resultBadge?.hasPrefix("✘ 3") == true)
    tab.lastDuration = .seconds(75)
    #expect(tab.resultBadge == "✘ 3 · 1m 15s")
    tab.lastExit = 0; tab.lastDuration = .milliseconds(12_400)
    #expect(tab.resultBadge == "12s")
    tab.title = "Mine"
    tab.shellTitle = "ignored"
    #expect(tab.title == "Mine")
    #expect(ShibuiCommand.path(from: "t;/a b", token: "t") == "/a b")
    #expect(ShibuiCommand.path(from: "x;/a", token: "t") == nil && ShibuiCommand.path(from: "t;rel", token: "t") == nil)
    _ = await model.closeAll()
}

/// Agent status (OSC 7501), bell and notification escapes raise one sound and a dot until the tab is looked at.
@Test @MainActor func agentStatusBellAndNotificationsRaiseAttentionOnceUntilSeen() async throws {
    let dir = FileManager.default.temporaryDirectory
    let model = TerminalWorkspaceModel()
    var sounds = 0
    model.playAttentionSound = { sounds += 1 }
    let agent = #"printf '\033]7501;state=working:app=claude\007'; sleep 0.3; printf '\033]7501;state=blocked:kind=permission\007'; sleep 0.3; printf '\007'; sleep 30"#
    try model.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", agent])
    let tab = try #require(model.selectedTab)
    // ConEmu progress (9;4) is not a notification; the iTerm2 form is.
    let notifier = #"printf '\033]9;4;1;50\007'; sleep 0.5; printf '\033]9;Build finished\007'; sleep 30"#
    try model.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", notifier])
    let other = try #require(model.selectedTab)
    // A plain bell: Claude Code's "terminal_bell" channel and most TUIs.
    try model.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"sleep 0.2; printf '\007'; sleep 30"#])
    let bell = try #require(model.selectedTab)
    // opencode (OpenTUI) only notifies when told which protocol to use; shells get osc777, which counts.
    try model.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c",
        #"[ "$OPENTUI_NOTIFICATION_PROTOCOL" = osc777 ] && printf '\033]777;notify;opencode;Session done\007'; sleep 30"#])
    let opentui = try #require(model.selectedTab)
    let deadline = ContinuousClock.now + .seconds(5)
    while (tab.programState != .blocked || !other.needsAttention || !bell.needsAttention || !opentui.needsAttention) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(400)) // let the bell after "blocked" arrive too
    #expect(tab.programState == .blocked && tab.needsAttention)
    #expect(other.needsAttention && bell.needsAttention && opentui.needsAttention)
    #expect(sounds == 4, "one sound per tab, not one per bell or report: \(sounds)")
    model.select(tab)
    #expect(!tab.needsAttention && other.needsAttention)
    model.isShown = { $0 === tab }
    model.raiseAttention(tab, bell: false) // on screen: no dot, no sound
    #expect(!tab.needsAttention && sounds == 4)
    _ = await model.closeAll()
}
