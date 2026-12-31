# Current change

Baseline: commit `89190a0`, 2026-12-01. The product at that commit is described in [design](design/README.md). The earlier change log was cleared and remains in git history.

Log each change after the baseline here: what changed, how it was verified, and anything left unverified.

## Theme files and rename to Shibui (2026-12-02)

- **Themes as files:** the 10 hardcoded themes are now JSON files in `Shibui/Resources/Themes/`, loaded by `ThemeStore`; users add themes in `~/Library/Application Support/Shibui/Themes/`. Settings › Theme gains Open Themes Folder, Reload Themes and a load-error list. The JSON was checked value by value against the old Swift tables (901 checks, 0 mismatches). Loader validation: regular `.json` files only, no symlinks (opened with `O_NOFOLLOW`), 64 KB cap, strict 6-digit hex for palette and ANSI, a fixed table for system color names. Tests: all bundled themes load; user override, variant fallback, and rejection of injection-style hex, unknown color names, oversized, non-JSON, symlinked and duplicate files.
- **Credits:** Gruvbox, Tokyo Night and One added to `THEME-NOTICES.txt`; full Apache-2.0 text added for Tokyo Night Day.
- **Rename:** Swifter → Shibui: folders, project, scheme, targets, module, bundle IDs `sito.kei.shibui` and `sito.kei.shibui.tests`, icon file, package script and user-visible strings. Info.plist now takes the bundle ID from the build setting. Name chosen from a first-pass web screen of 26 candidates, not a legal trademark search.
- **Settings:** kept in `UserDefaults`. `SettingsMigration` copies theme, font, size, indentation, wrap, appearance, navigator and recents from `sito.kei.swifter` once on first launch, leaving the old domain unchanged. Tested in a unit test and by launching the packaged Release app against the real old preferences: theme, font, appearance and all 7 recent folders carried over. That launch measured 39 MB footprint idle.
- Tests: 129 passed once, but that build still carried the old bundle ID in Info.plist. After the Info.plist fix, two full runs hung after 68 passed tests, blocked in `open()` on the first read under `~/Documents`, most likely the macOS privacy prompt for the new app identity. The full suite under the final bundle ID is NOT_RUN to completion. `dist/Shibui.app` packages and passes `codesign --verify --strict`. Not checked by hand: the Settings theme buttons, a hand-written user theme, and the app in daily use under the new name. `dist/Swifter.app` (old build) is still in `dist/`.

## Changes tab and unlimited folders (2026-12-02)

- **Folder size:** the 5,000-entry limit is gone; the 32-level depth limit stays. Test: a folder of 5,511 entries opens.
- **Changes tab** replaces the navigator's CHANGES section: file list on the left, diff against HEAD on the right, Open in New Tab, double-click a diff line to open the file there. New `Shibui/Git/ChangesView.swift`; `Git.parseDiff`, `Git.diff(for:)`, `Snapshot.entries` (paths git reported, so folders aren't listed); status now lists untracked files individually (`--untracked-files=all`). Tests: diff parsing, a real repository with modified, untracked-in-a-new-folder and deleted files, and the tab's open/close lifecycle.
- 126 tests pass (two full runs). Not checked by hand: the Changes view in the running app, and memory with a very large folder.

## Terminal tab close and split divider cursors (2026-12-22)

- **Whole-tab close:** closing a terminal tab now closes every pane in that tab after one confirmation, rather than closing only the focused pane first. `Workspace.close(_: WorkspaceTab)` routes terminal tabs to `closeTerminalTab`; the existing `TerminalWorkspaceModel.close(_:confirmed:)` remains the single close/confirmation path.
- **Split divider cursor:** terminal split dividers use the existing `ResizeCursorRegion` AppKit hover behavior. Horizontal splits show `resizeLeftRight`; vertical splits show `resizeUpDown`. The drag gesture still updates `TerminalTab.splitFractions`.
- **Changed files:** `Shibui/Workspace/Workspace.swift`, `Shibui/Workspace/WorkspaceView.swift`, `Shibui/Terminal/TerminalWorkspace.swift`, `Shibui/Git/ChangesView.swift`, `ShibuiTests/TerminalTests.swift`.
- **Verification:** Debug app build passed (`xcodebuild -scheme Shibui -configuration Debug -destination platform=macOS build`). Targeted test run passed, including `cmdWCloseTerminalTabClosesAllPanesWithOneConfirmation`, the existing split-pane close lifecycle test and `TerminalTests`. The cursor change was compiled but not manually observed in the running app; hover cursor behavior is NOT_OBSERVED by hand.

## Features borrowed from Tern (2026-12-24)

Scope: the agreed list from a review of stencil.so/tern, minus anything needing a daemon, agents or the web stack. Risk: standard (new terminal input channel, new file readers). No new dependencies; PDFKit, AVKit and SQLite3 ship with macOS.

- **Terminal tab titles** follow the shell's OSC 0/2 title (control characters stripped, 120 chars max). Rename… still wins (`TerminalTab.customTitle` > `shellTitle` > "Terminal N").
- **Last command status:** the tab shows `✘ N` after OSC 133;D with a non-zero status (needs shell prompt integration), or when the shell exits non-zero.
- **`shibui <file>[:line[:col]]`** in a Shibui terminal opens the file in that window. The helper is written to `~/Library/Application Support/Shibui/bin` and put first on the shell's `PATH`. It prints a private OSC 7717 carrying a per-shell random token (`SHIBUI_OPEN_TOKEN`), so printed output can't forge a request. Paths must be absolute and free of control characters, and they go through the existing `TerminalLink.file` check (regular file only).
- **Editor footer:** `Ln, Col` for editable documents (shown even outside git), plus `vs HEAD` beside the gutter change counts.
- **⌘1–⌘8 / ⌘9** select tab N or the last tab (View › Select Tab).
- **⌘K command palette** (`Shibui/Search/CommandPalette.swift`): every enabled menu leaf, read from the live menu bar, with its shortcut, plus `Theme › …` entries that preview live as you move through them. Esc puts the original theme back.
- **Key hints** footer in Quick Open, Find in Workspace, Go to Line and the palette.
- **Quit/close prompt** names the terminals it will stop.
- **Viewers** (`Shibui/Preview/FileViewer.swift`): PDF, audio/video, and a read-only SQLite browser (table list plus one statement box). SQLite is opened read-only with `query_only`, after checking the file header; it rejects non-read-only statements and caps results at 500 rows and 5 s. CSV now uses the same `TableGrid`.
- **Last session** startup option: saved at quit, or when the last window closes (before its terminals stop). Restores each window's folder, files, the selected file's caret and a new shell in each terminal's last folder. Files that no longer exist are skipped.
- **Verification:** Debug build passed. Full `xcodebuild … test` gave 137/137 passing on three consecutive runs. New tests: `shellTitleExitStatusAndShibuiCommandReachTheTab` (real PTY: forged OSC ignored, helper opens file:2:3, title, exit 3, rename precedence), `sqliteReaderIsReadOnlyAndCapped`, `sessionSnapshotRoundTripsAndSkipsMissingFiles`, `commandPaletteListsEnabledMenuLeavesWithShortcuts`. Fixed during the work: re-reporting the full caret callback on every edit broke `editorNavigationFollowsScrollAndEdits` in full runs; now only the position is re-reported. One earlier run failed `emptyTabStripSpaceBehavesLikeATitleBarButTabsAndButtonsDoNot` (window zoom); it passed in the three runs after and was not investigated.
- **NOT_OBSERVED by hand:** the palette, theme preview, the viewers, ⌘1–9, the footer and session restore in the running app; OSC 133 with a real zsh/bash prompt-integration setup.

## Follow-up: preview reloads, remaining Tern items (2026-12-24)

- **Preview no longer reloads on tab or window switches.** Before: every `select()` called `stop()`, which cleared the output and gave the web view a new `.id`, so the page rebuilt on every switch, including between a document's editor and preview tabs. Now `select()` keeps the output when the document is unchanged; `refresh()` skips when the hash of document and text matches what is on screen; and the web view is never rebuilt, because `MarkdownPreview`'s coordinator already skips unchanged source. While its preview tab is open, the preview stays mounted at zero width even when not shown. Edits re-render 0.5 s after typing stops when the preview is visible, and after 2 s idle when it is hidden (`ponytail:` fixed delay). Window focus never triggered a render; it only refreshes git.
- **Caret restored for every reopened file** (`SessionSnapshot.File`, applied through `EditorDocument.initialReveal` when the editor first becomes active).
- **Command run time** on terminal tabs, from OSC 133;C to D, timed when parsed and shown when 2 s or more (`✘ 1 · 12s`, `12s`).
- **Verification:** full suite 138/138 passing on 6 of 7 runs. New test: `previewSurvivesTabSwitchesAndCatchesUpWhileHidden`. The session and terminal tests were extended. The one failure was `editorNavigationFollowsScrollAndEdits` (line 182). It is **pre-existing and flaky**: the baseline with these changes stashed failed it 2 of 6 runs.
- **NOT_OBSERVED by hand:** the preview behaviour in the running app (large Mermaid/draw.io documents especially), restored carets, and duration badges with a real zsh/bash integration.

## Terminal split drag: no flicker, steady cursor (2026-12-24)

- **Why it flickered:** SwiftTerm resizes synchronously unless it is in a live resize (`setFrameSize` → `processSizeChange`). Each mouse event of a divider drag therefore reflowed the buffer and sent SIGWINCH to the shell.
- **Fix, live resize kept:** while any divider is dragged, `ResizeCursorRegion.CursorView.isDragging` is set, and the terminal view reports `inLiveResize`. SwiftTerm then takes its own window live-resize path: one queued size per frame, plus Metal redraw throttling. This covers the terminal split dividers and the navigator divider that resizes the terminal pane. (A first attempt that resized only on release was replaced.)
- **Why the cursor flipped:** other views (SwiftTerm's iBeam `cursorUpdate`, the hosting view) still received mouse events during the drag and set their own cursor. **Fix:** the divider runs the drag in its own event-tracking loop, as NSSplitView does: `nextEvent(matching: dragged/up, mode: .eventTracking)`. It pushes the resize cursor and disables cursor rects until release, so no other view sees the mouse mid-drag. All `ResizeCursorRegion` dividers share this; the terminal split now uses it in place of a SwiftUI `DragGesture`. Dividers also accept the first click in an inactive window. A bug where vertical dividers measured `x` is fixed.
- **Accessibility:** the split divider has a percent value and 5% increment/decrement actions.
- **Verification:** `ShibuiTests/DividerDragTests.swift` builds a real window with a split terminal and confirms the hit test lands on the divider. It drives the tracking loop with a scripted event sequence (the shared event queue is unusable with parallel tests), then checks: resize cursor current on every drag step; the terminal in live resize during the drag and out of it afterwards; the left pane over 100 pt wider. `verticalDividerReportsWholeDragInSwiftUIDirection` covers the y direction. Full suite: 140/140 on 3 of 5 runs. The failures were the known flaky `editorNavigationFollowsScrollAndEdits` and `emptyTabStripSpaceBehavesLikeATitleBarButTabsAndButtonsDoNot` (zoom), both seen before this change. Dragging in the running app was not observed by hand (this shell has no accessibility permission to post real mouse events).

## Workspace Shelf (2026-12-30)
- Added a right-edge Workspace Shelf overlay in `WorkspaceView`: visible handle, semantic cards for open windows and recent folders, active terminal/path summaries, click-to-focus, and Open Workspace.
- Added `Show Workspaces` (`⌃⌘W`) to the View commands. It toggles the shelf through an in-process notification and does not add a new persistence model or live terminal screenshots.
- Existing open windows are focused through `WorkspaceRegistry`; closed recent folders use the existing `RecentActions.openFolder` path.
- Verification: `xcodebuild -project Shibui.xcodeproj -scheme Shibui -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/shibui test -quiet` passed before the final menu-only compile adjustment; final build passed. Live shelf interaction was not observed by hand.

## All workspaces in one window (2026-12-30)
- `WorkspaceHost` (in `App/WindowSupport.swift`) gives each window a list of workspaces. All of them stay mounted, so shells keep running and editors keep undo and scroll; only the active one is shown and hit-testable. When you switch, first responder is cleared so keys can't reach a hidden terminal.
- `Workspace.focusWindow()` routes through the host, so every existing "this folder/file is already open" path now switches workspace instead of focusing another window.
- Open Folder (⌥⌘O), Open Recent folders, the welcome screen's recents and the shelf's Add Workspace… add a workspace to the current window. An empty active workspace is reused. With the "Terminal" startup setting, a shell starts in the new folder. Open Folder in New Window (⇧⌥⌘O) still opens a separate window.
- View menu: Show Workspaces ⌃⌘W, Next/Previous Workspace ⌃⌘] / ⌃⌘[, Close Workspace (asks about unsaved files and running terminals; the window always keeps one workspace). The shelf lists this window's workspaces first, then other windows' and recent folders; a card's context menu has Close Workspace.
- Closing the window asks about the unsaved files and running terminals of every workspace in it. "Last session" now saves every workspace and restores them all into one window. `WindowSeed.restore` was removed.
- Verification: new test `workspaceHostSwitchesAndClosesWorkspacesInOneWindow`. Full suite 141/141 on 2 of 3 runs; the third failed the known flaky `emptyTabStripSpaceBehavesLikeATitleBarButTabsAndButtonsDoNot` (zoom). A screenshot of the relaunched Debug app shows the normal layout. NOT_OBSERVED: switching, the open shelf and close prompts in the running app. This shell can't send clicks or keys.

## Herdr-style layout: workspaces left, files right (2026-12-30)
- Reference: Herdr desktop app's `main` layout (herdrdev/herdr-app `defaults/layouts/main.json`). It has a Spaces sidebar on the left, tabs and panes in the middle, and a Files/Changes panel on the right that is hidden by default. We took the sidebar and the Files panel. Changes stays a full-width tab (user decision), and the agents list is out of scope.
- **Workspaces sidebar** (`WorkspaceSidebar` in `WorkspaceView.swift`) is drawn by each workspace's view when it has a host, so it shares the window backdrop. The traffic lights and a window-drag band sit at its top. Rows show a letter mark with a colour stable per name, the name, branch and terminal count, and ✘ / unsaved markers; right-click offers Close Workspace, Reveal in Finder and Copy Path. Recent folders follow. A workspace with no folder takes its first terminal's folder name (`~` at home).
- **Rail** (user decision: fold, don't hide). ⌃⌘S or the sidebar button folds it to 80 pt of letter marks, with an accent ring on the active one and a status dot. Saved in `workspaces.rail`.
- **Files panel on the right:** the navigator and Find in Workspace moved from the left to the right of the cards. Its toggle (`sidebar.right`, ⌥⌘S) is at the right end of the tab strip, and the resize handle sits on its left edge. Tabs start at the card edge in a window, or past the traffic lights in a bare `WorkspaceView`.
- **Keys:** ⌃⌘1…9 select a workspace (View › Select Workspace); ⌃⌘] / ⌃⌘[ unchanged. The floating shelf and ⌃⌘W are removed.
- Tests: position expectations in the layout, terminal, tab-click, tab-drag and title-bar tests were moved to the new geometry, and the divider test hides the navigator so its handle isn't mistaken for the split. Full suite 141/141 on 3 consecutive runs. A screenshot of the relaunched Debug app shows the sidebar, terminal card and right navigator laid out as intended. NOT_OBSERVED: the rail, switching via the sidebar and ⌃⌘1…9 in the running app (no input permission here).

## Minimal workspaces pane, state-aware pane toggles (2026-12-30)
- The workspaces sidebar is now 200 pt with one 28 pt line per workspace: an 18 pt letter mark, the name, and a 6 pt dot only for a failed command (red) or unsaved files (grey). The active row gets a faint fill. Branch, terminal count and ⌃⌘N moved into the row's tooltip, and VoiceOver still reads them. The WORKSPACES and RECENT headers are gone, and recent folders moved into the quiet "+ Add workspace" menu. In the rail, inactive marks are dimmed and the active one is ringed.
- `PaneToggleIcon` is a window outline whose side panel is filled when open and outlined when closed, mirrored for the left fold button and the right files toggle. The files toggle also turns primary while open, and its tooltip says Show/Hide files.
- Verification: build passed. Full suite 140/141: only the known flaky `editorNavigationFollowsScrollAndEdits` failed. Screenshots of the relaunched Debug app, expanded and rail (`workspaces.rail` set via `defaults`, then removed), show both states and the icons as intended. NOT_OBSERVED: hover tooltips, the + menu and the open files-panel icon state.

## Frosted workspace marks (2026-12-30)
- `WorkspaceMark` is now a frosted tile. It uses `.ultraThinMaterial` with a translucent wash of the name's colour (0.16 inactive, 0.28 active, 0.3 under Reduce Transparency) and a 0.5 pt light hairline edge. The letter uses primary/secondary text instead of white. Only the active mark gets a soft drop shadow (stronger in dark mode), and that shadow replaces the rail's ring. Sizes: 20 pt in the expanded list, 32 pt in the rail.
- Verification: build passed and the full suite ran (see the result in the session). A crop of the relaunched Debug app shows the active mark in the rail: frosted, tinted, edged and shadowed. NOT_OBSERVED: the expanded list and an inactive mark beside an active one. Seeding two workspaces through the saved session did not load.

## Terminal attention: agent status, bell, notifications (2026-12-30)
- **Signals** (`Terminal.swift`):
  - **OSC 7501** (Program Status Protocol). SwiftTerm already parses it and answers the support query, so Claude Code v2.1.295+ reports working/blocked/done to it unprompted. `TerminalPolicy.programStatusChanged` keeps the most urgent state per pane (blocked > error > done > working > idle) and the tab takes the most urgent across its panes (`TerminalTab.programState`).
  - **BEL** (`bell(source:)`).
  - **Desktop-notification escapes:** OSC 9, except ConEmu's 9;4 progress; OSC 777;notify; and OSC 99.
- **Attention** (`TerminalWorkspaceModel.raiseAttention`):
  - It fires on a bell, a notification escape, or a pane moving into blocked, error or done. If the tab is on screen (app active, key window, active workspace, tab in front: `Workspace.showing`), a bell beeps as before and nothing else happens.
  - Otherwise the tab gets `needsAttention` and one "Glass" sound plays. More bells or reports don't repeat it until you look.
  - Looking clears it: selecting the tab, focusing a pane, or the app or window becoming active with that tab in front.
  - Setting: Settings › "Play a sound when a terminal needs attention" (`terminal.attentionSound`, default on).
- **Dots:** an accent dot on the terminal tab and on the workspace's row and rail mark. Priority there is attention (accent, 7 pt) > failed command (red) > unsaved (grey). VoiceOver says "a terminal needs your attention".
- **Limit:** attention is event-based, so an agent that is still blocked after you glanced at it shows no dot (`ponytail:` in `TerminalTab`).
- **Verification:** new test `agentStatusBellAndNotificationsRaiseAttentionOnceUntilSeen`. It uses real PTYs: 7501 working→blocked plus a later bell gives one sound; 9;4 progress is ignored and OSC 9 counts; a plain BEL counts; selecting clears; on-screen raises nothing. Full suite 142/142 on 2 consecutive runs. NOT_OBSERVED: the sound, the dots in the running app, and a real Claude Code/Codex session.

## Agent CLI notifications checked; workspaces bottom bar (2026-12-30)
- **Agent CLIs** (installed versions, read from their source/docs):
  - Claude Code 2.1.353 uses OSC 7501 status, which SwiftTerm answers. No setup.
  - Codex 0.172: `[tui] notifications` defaults to on with condition `unfocused`. `notification_method = "auto"` sends OSC 9 only to terminals it recognises, so it sends BEL here, which is handled.
  - opencode 2.5.1 (OpenTUI) sends OSC 99/777/9 only to recognised terminals, or when `OPENTUI_NOTIFICATION_PROTOCOL` is set. Shibui shells now get `OPENTUI_NOTIFICATION_PROTOCOL=osc777` unless the user already set it. opencode also plays its own sound.
  - freehand 0.2.2 rings BEL after turns longer than 30 s (`"notify": "bell"`, default). Nothing is emitted when it waits on a question mid-turn.
  - SwiftTerm sends focus in/out (DECSET 1004) on first-responder and key-window changes, so "only when unfocused" agents work.
- **Placement setting:** Settings › Workspaces: Left sidebar | Bottom bar (`workspaces.placement`).
  - The bottom bar (`WorkspaceBar`) is a 30 pt strip under the cards with capsule chips (mark, name, status dot) and the + menu. It has the same tooltip and context menu as the sidebar rows, now shared as `AddWorkspaceMenu`, `WorkspaceMenuItems` and `WorkspaceStatusDot`.
  - With the bottom bar, tabs start past the traffic lights, and the ⌃⌘S fold command is disabled.
- **Verification:**
  - The attention test now also covers the opencode path: a shell sees `osc777` and its OSC 777 notify raises attention. Full suite 142/142 on 2 runs.
  - A screenshot of the relaunched Debug app with `workspaces.placement = "Bottom bar"` (set via `defaults`, then removed) shows no left sidebar, tabs after the traffic lights, and the bottom strip.
  - NOT_OBSERVED: real agent sessions, the Settings picker, and the bar with several workspaces.

## Welcome screen and icon follow the workflow (2026-12-31)
- **Welcome** (`WelcomeView`): shows the app icon instead of a generic glyph. Without a folder: Open Folder as Workspace, New Terminal, Open File; up to four recent folders under RESUME, then files. With a folder: New Terminal, Go to File, Search in Folder, and "Review N Changed Files" (⌃⇧G) only when git reports changes.
- **Icon** (`scripts/generate-icon.swift`, `Shibui.icns`): frosted shell with a workspace rail (active mark solid), an editor card behind and a dark terminal card in front with a prompt and caret.
- Verification: Debug build passed; icon rendered and checked at 256/64/32 px. NOT_OBSERVED: the welcome screen in the running app (no screen-capture permission in this shell).
