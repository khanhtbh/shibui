import AppKit
import SwiftUI

/// Per-window close protection and bookkeeping. Closing a window asks about the unsaved documents
/// and running terminals of every workspace in it, and unregisters them once it is really closing.
struct TerminalWindowGuard: NSViewRepresentable {
    let host: WorkspaceHost
    func makeNSView(context: Context) -> GuardView {
        let view = GuardView()
        view.host = host
        return view
    }
    func updateNSView(_ view: GuardView, context: Context) { view.host = host }

    final class GuardView: NSView {
        var host: WorkspaceHost? { didSet { proxy?.host = host; if let window { host?.window = window } } }
        private var proxy: CloseDelegate?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, proxy == nil else { return }
            let proxy = CloseDelegate()
            proxy.host = host
            proxy.original = window.delegate
            self.proxy = proxy
            window.delegate = proxy
            host?.window = window
        }
    }

    final class CloseDelegate: NSObject, NSWindowDelegate {
        weak var original: (any NSWindowDelegate)?
        weak var host: WorkspaceHost?
        private var closing = false
        private var documentsConfirmed = false
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard let host else { return original?.windowShouldClose?(sender) ?? true }
            let workspaces = host.all
            // Closing the last window, then quitting, still restores it. Saved before terminals close.
            if WorkspaceRegistry.shared.all.allSatisfy({ open in workspaces.contains { $0 === open } }) {
                SessionSnapshot.save(workspaces)
            }
            // Unsaved documents first: the answer is final, so a later terminal prompt cannot undo it.
            if !documentsConfirmed {
                for workspace in workspaces where workspace.documents.contains(where: \.needsSaveConfirmation) {
                    host.activate(workspace)
                    guard workspace.confirmAllDocuments() else { return false }
                }
                documentsConfirmed = true
            }
            let running = workspaces.filter(\.terminals.hasRunningSessions)
            guard !running.isEmpty else { return original?.windowShouldClose?(sender) ?? true }
            guard !closing, running.allSatisfy({ $0.terminals.confirmStop() }) else { documentsConfirmed = false; return false }
            closing = true
            Task { @MainActor in
                defer { closing = false }
                for workspace in running where !(await workspace.terminals.closeAll()) {
                    documentsConfirmed = false
                    return
                }
                sender.performClose(nil)
            }
            return false
        }
        func windowWillClose(_ notification: Notification) {
            for workspace in host?.all ?? [] {
                WorkspaceRegistry.shared.remove(workspace)
                Task { await workspace.shutdown() }
            }
            original?.windowWillClose?(notification)
        }
    }
}
