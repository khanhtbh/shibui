# Verification

Baseline `89190a0` (2026-12-01).

## Build, test, package

```bash
xcodebuild -project Shibui.xcodeproj -scheme Shibui \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/shibui test
bash scripts/package-app.sh   # Release build, copies to dist/, codesign --verify --strict
```

Tests use Swift Testing, in `ShibuiTests/`: editor, navigation and highlighting (`ShibuiTests`), multi-cursor, Quick Open and search, external file monitor, git (parsers plus real temporary repositories), terminal, recents, icons, CSV and draw.io.

## Memory

Measure a Release build, never Debug. Use `footprint <pid>` for the total, `vmmap -summary <pid>` and `vmmap <pid> | grep IOSurface` for GPU drawables, and `heap -sortBySize <pid>` for malloc classes. WebKit previews run in separate WebContent processes; report them separately. Record open files, terminals, previews used and uptime with every number.

## Baseline evidence

- Tests: 129 passed after theme files and the rename (2026-12-02), on a build that still carried the old bundle ID; the full run under the final `sito.kei.shibui` ID is not yet complete (see current-change). 126 passed after the Changes tab and entry-limit removal (2026-12-02); 122 passed, 0 failed, on `89190a0` (2026-12-01, macOS 27.2.1 arm64).
- Memory: Release build with an empty window, 42 MB footprint idle. This was measured just before inactive editors were hidden (now in the baseline). A long-running Debug session with 3 files and 2 terminals measured 294 MB, with a 563 MB peak: mostly window and layer drawables plus SwiftUI/AppKit heap. No memory budget is set.

## Known limitations

- Highlighting is lexical and scopes are brace-based; there is no semantic or compiler-backed analysis.
- Without the 5,000-entry limit, a very large folder (a home directory, a monorepo) loads its whole tree into memory and the navigator, Quick Open and workspace search all scale with it. Nothing caps this now.
- Diff colors are per line, so text inside multi-line strings or comments may be colored wrongly. Very large diffs are capped by git's 4 MB output limit.
- Workspace search covers saved files in the navigator inventory only, not unsaved buffers.
- Multi-cursor undo keeps a full-text snapshot per grouped edit, which is costly for very large files. Indent, outdent and comment apply to the primary selection only.
- Git: marks reflect the saved file against HEAD (staged and unstaged together); the Changes tab is read-only; there is no commit or history UI.
- Terminal: bare file names without a slash are not clickable. Detached processes can survive a closed terminal. The terminal is not a sandbox. Ocean, Dusk and Forest share System's ANSI colors.
- Previews: draw.io does not reproduce stencil shapes, remote images, HTML labels or edge routing. Mermaid and Markdown performance on hostile input is bounded only by the limits in the technical overview.
- Tokyo Night's light variant comes from folke/tokyonight.nvim (Apache-2.0); its full license text ships in `THEME-NOTICES.txt`. All other bundled themes are MIT. Gruvbox declares MIT only in its README and package.json.
- Existing tests read `ThemeStore.shared`, which includes the real user themes folder; a user theme overriding a bundled name could change their results.
- `editorNavigationFollowsScrollAndEdits` failed once in about ten full runs (minimap click scroll); it is a possible timing flake.
- Not checked by hand: Command-click in a live shell, the Changes tab (layout, double-click to a line, a repository with thousands of changes), opening a very large folder, the right-click outline, the tab-drag cursor, terminal colors, and multi-window quit with unsaved files.
