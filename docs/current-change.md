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
