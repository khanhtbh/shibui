import AppKit
import SwiftUI
import SwiftTerm
import Testing
@testable import Shibui

/// Drives a real split divider through AppKit event dispatch: the drag runs in the divider's own
/// tracking loop, the resize cursor holds throughout, and terminals resize live as a live-resize.
@Test @MainActor func terminalSplitDragKeepsCursorAndResizesLive() async throws {
    let workspace = Workspace()
    workspace.navigatorVisible = false // its resize handle would also be a tall divider right of x 400
    let dir = FileManager.default.temporaryDirectory
    try workspace.terminals.addTerminal(directory: dir, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
    let tab = try #require(workspace.terminals.selectedTab)
    try workspace.terminals.addSplit(to: tab, executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], direction: .right)
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 1200, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(400))
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let divider = try #require(all(host).compactMap { $0 as? ResizeCursorRegion.CursorView }.first { d in
        let f = d.convert(d.bounds, to: nil); return f.height > 200 && f.minX > 400 })
    let left = try #require(tab.session.terminalView as? LocalProcessTerminalView)
    let startWidth = left.frame.width
    let mid = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
    func event(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: mid.x + dx, y: mid.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    var duringDrag: [(cursor: Bool, live: Bool)] = []
    // `adjust` is unused by the terminal divider (SwiftUI updates reassign `drag`), so it is a safe probe.
    divider.adjust = { _ in duringDrag.append((NSCursor.current == .resizeLeftRight, left.inLiveResize)) }
    // Scripted instead of the shared event queue, which parallel tests also use.
    var script = try stride(from: CGFloat(10), through: 120, by: 10).map { try event(.leftMouseDragged, $0) } + [try event(.leftMouseUp, 120)]
    let real = ResizeCursorRegion.CursorView.nextDragEvent
    ResizeCursorRegion.CursorView.nextDragEvent = { _ in script.isEmpty ? nil : script.removeFirst() }
    defer { ResizeCursorRegion.CursorView.nextDragEvent = real }
    // Parallel tests' windows can hold key status, so dispatch is checked by hit-testing and the press
    // goes straight to the divider; it returns after the scripted mouse-up.
    #expect(host.hitTest(host.convert(mid, from: nil)) === divider)
    divider.mouseDown(with: try event(.leftMouseDown, 0))
    #expect(duringDrag.count == 12 && duringDrag.allSatisfy { $0.cursor && $0.live }, "\(duringDrag)")
    #expect(!ResizeCursorRegion.CursorView.isDragging && !left.inLiveResize)
    try await Task.sleep(for: .milliseconds(200))
    #expect(left.frame.width > startWidth + 100)
    _ = await workspace.terminals.closeAll()
}
