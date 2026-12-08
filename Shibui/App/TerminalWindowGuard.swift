import AppKit
import SwiftUI

/// Per-window close protection and bookkeeping. Each window has its own guard, workspace and
/// close delegate: closing one window asks about that window's running terminals and unsaved
/// documents only, and unregisters its workspace once the window is really closing.
struct TerminalWindowGuard: NSViewRepresentable {
    let workspace: Workspace
    func makeNSView(context: Context) -> GuardView {
        let view = GuardView()
        view.workspace = workspace
        return view
    }
    func updateNSView(_ view: GuardView, context: Context) { view.workspace = workspace }

    final class GuardView: NSView {
        var workspace: Workspace? { didSet { proxy?.workspace = workspace; workspace?.window = window } }
        private var proxy: CloseDelegate?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, proxy == nil else { return }
            let proxy = CloseDelegate()
            proxy.workspace = workspace
            proxy.original = window.delegate
            self.proxy = proxy
            window.delegate = proxy
            workspace?.window = window
        }
    }

    final class CloseDelegate: NSObject, NSWindowDelegate {
        weak var original: (any NSWindowDelegate)?
        weak var workspace: Workspace?
        private var closing = false
        private var documentsConfirmed = false
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard let workspace else { return original?.windowShouldClose?(sender) ?? true }
            // Unsaved documents first: the answer is final, so a later terminal prompt cannot undo it.
            if !documentsConfirmed {
                guard workspace.confirmAllDocuments() else { return false }
                documentsConfirmed = true
            }
            guard workspace.terminals.hasRunningSessions else { return original?.windowShouldClose?(sender) ?? true }
            guard !closing, workspace.terminals.confirmStop() else { documentsConfirmed = false; return false }
            closing = true
            Task { @MainActor in
                defer { closing = false }
                if await workspace.terminals.closeAll() {
                    sender.performClose(nil)
                } else {
                    documentsConfirmed = false
                }
            }
            return false
        }
        func windowWillClose(_ notification: Notification) {
            guard let workspace else { original?.windowWillClose?(notification); return }
            WorkspaceRegistry.shared.remove(workspace)
            Task { await workspace.shutdown() }
            original?.windowWillClose?(notification)
        }
    }
}
