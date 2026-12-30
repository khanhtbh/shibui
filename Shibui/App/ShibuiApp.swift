import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let workspaces = WorkspaceRegistry.shared.all
        guard !workspaces.isEmpty else { return .terminateNow }
        SessionSnapshot.save(workspaces)
        // Every confirmation happens before anything is stopped, so cancelling in any window
        // leaves all windows exactly as they were.
        for workspace in workspaces {
            workspace.focusWindow()
            guard workspace.terminals.confirmStop(), workspace.confirmAllDocuments() else { return .terminateCancel }
        }
        Task {
            for workspace in workspaces {
                if !(await workspace.terminals.closeAll()) {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            for workspace in workspaces { await workspace.shutdown() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Windows are independent workspaces; merging them into tabs would hide a workspace
        // whose terminals or unsaved files still need attention.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Load themes now; reload on activation so edits made in another app show up.
        _ = ThemeStore.shared
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ThemeStore.shared.reload() }
        }
    }

    /// Keeps the app alive after the last window is closed, so the Dock icon can be
    /// right-clicked to open a new window (WindowGroup does this automatically on reopen).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// One-time copy of the user's settings from the app's former name ("Swifter", `sito.kei.swifter`).
/// The old domain is only read, never changed. Window frames are not copied.
// ponytail: remove once no one runs a pre-rename build.
enum SettingsMigration {
    static let oldDomain = "sito.kei.swifter"
    static let doneKey = "migration.fromSwifter"
    static let keys = ["appearance.mode", "appearance.glass", "appearance.shellTint", "editor.theme", "editor.font",
                       "editor.size", "editor.tabWidth", "editor.wrap", "navigator.openEditorsExpanded",
                       "recent.files", "recent.folders"]

    static func run(into defaults: UserDefaults, from old: UserDefaults?) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old else { return }
        // A value already set in the new domain wins.
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }
}

@main struct ShibuiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // Before any view reads @AppStorage.
    init() { SettingsMigration.run(into: .standard, from: UserDefaults(suiteName: SettingsMigration.oldDomain)) }
    var body: some Scene {
        WindowGroup("Shibui", id: "main", for: WindowSeed.self) { $seed in
            WorkspaceWindow(seed: seed)
        } defaultValue: {
            WindowSeed()
        }
        .defaultSize(width: 1250, height: 800)
        .windowStyle(.hiddenTitleBar)
        .commands { WorkspaceCommands() }
        Settings { PreferencesView() }
    }
}
