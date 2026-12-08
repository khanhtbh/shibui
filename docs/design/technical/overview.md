# Technical overview

Baseline `89190a0` (2026-12-01). Describes implemented behavior only.

## Platform and dependencies

- macOS 14+, Swift 6.2+, SwiftUI app shell with AppKit views where SwiftUI falls short (editor, terminal, menus, window chrome).
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT), pinned by revision `282c3c3` in the Xcode package lock.
- Offline web bundle in `Shibui/Resources/Markdown` (about 1.2 MB), built from `Renderer/`: marked 18.2.1, DOMPurify 3.4.18, Pele 1.13.0 (Mermaid), Temml 0.14.0 (math), hyparquet 1.33.2 with hyparquet-compressors 1.1.3; esbuild 0.28.2. Rebuild with `npm ci --ignore-scripts && npm run build && npm run licenses` in `Renderer/`, and commit the lockfile and the bundle together. Xcode builds never run npm.
- No runtime network access is needed. Git is `/usr/bin/git`.

## Source layout

| Folder | Responsibility |
|---|---|
| `App/` | App entry, windows (`WindowGroup` keyed by `WindowSeed`), menu commands, `WorkspaceRegistry`, recents actions, quit/close guards |
| `Workspace/` | `Workspace` (per-window state: folder, documents, tabs, preview) and `WorkspaceView` (layout, tab strip, document card) |
| `Editor/` | `SwiftEditor` (NSTextView), gutter, sticky scope headers, minimap, language/preview plugin registry, highlighter, external file monitor |
| `Navigator/` | Folder reading and watching, navigator pane, file operations, recents store |
| `Search/` | Quick Open, Go to Line, workspace search |
| `Git/` | `Git` command layer, `GitWatcher`, `GitModel`, badges and status bar |
| `Terminal/` | `TerminalSession` (one PTY), `TerminalWorkspaceModel` (tabs, splits), link and drop handling |
| `Preview/` | WebKit Markdown/HTML views, draw.io parser and canvas, CSV and Parquet tables |
| `Appearance/` | Themes and palettes, shell surfaces, file icons |
| `Settings/` | Preferences window |

## Ownership and concurrency

Each window owns one `Workspace`: folder, documents, tab order and pins, a `TerminalWorkspaceModel`, a `GitModel` and preview state. Menu commands act on the focused window's workspace through `focusedSceneValue`. `WorkspaceRegistry` weakly tracks every workspace. Opening a file or folder that another window already has focuses that window instead. Quit asks every window about unsaved documents and running terminals before stopping anything.

UI state is `@MainActor`. Folder reads, search, git and file monitoring run off the main thread; results carry a generation token or revision so stale work is dropped.

## Documents

`EditorDocument` holds text, file URL, the on-disk baseline bytes, dirty state, an optional image, pending external change or error, and a reload counter. Saving fails if the disk no longer matches the baseline. `ExternalFileMonitor` watches the parent folders of open files: clean documents reload, dirty ones keep both versions and show a reload/keep banner. Images open as viewers and Parquet opens read-only. No file-size cutoff is applied.

## Editor

`CodeTextView` (NSTextView) sits in `CodeScrollView` with:

- `LineNumberRuler`: line numbers, git change bars, and Stage/Discard buttons on hover over a changed run.
- `ScopeHeaderView`: sticky headers from brace-based `CodeOutline`, without indentation scopes.
- `CodeMapView`: syntax-colored minimap with git ticks.

Highlighting is lexical: each `BuiltinLanguagePlugin` is registered in `PluginRegistry.builtin` by extension. Languages: Swift, Kotlin, Dart, Java, JavaScript, TypeScript, Python, C, C++, C#, Rust, SQL, shell, PowerShell, Markdown, JSON, YAML, HTML/XML, SVG, CSS/SCSS, Mermaid, draw.io, CSV, Parquet and plain text.

Multiple selections are tracked explicitly, because AppKit collapses multiple empty ranges. A multi-caret edit applies from the end and registers one snapshot undo; single-caret editing uses native undo. `EditorReveal` carries a 1-based line and column, and only the active editor consumes it.

Every open document keeps its editor alive in a ZStack. Inactive editors are `isHidden`, not just transparent, so AppKit releases their layer backing stores.

## Navigator and search

`FolderReader` skips symlinks and `.git`, `.build`, `.gradle`, `.dart_tool`, `node_modules`, `build`, `dist`, `target`, `Pods`, `DerivedData` and `.venv`. It has no entry limit and stops at 32 levels. `FolderWatcher` (recursive FSEvents, coalesced) reloads the tree when files change outside the app; changes inside excluded folders are ignored. The navigator offers new file/folder, cut/copy/paste, preview, Reveal in Finder, Copy Path and Move to Trash. Moves keep open documents pointed at the new paths, and trashing refuses items with unsaved documents.

Quick Open fuzzy-ranks file names and relative paths. Workspace search reads saved UTF-8 files from the navigator inventory off the main thread. Options are case, whole word and line-local regex. It is cancellable and stops at 2,000 matches, and it reports skipped files. It does not search unsaved buffers.

## Git

Every call runs `/usr/bin/git` with an argument array and a fixed environment, with `--no-optional-locks` for reads, off the main thread. Default limits are an 8 s timeout and a 4 MB output cap; root lookup takes 4 s, HEAD content and blame 6 s.

- Reads: `status --porcelain=v2 -z --branch` (badges, branch, ahead/behind, Changes list; untracked files listed individually), `diff -U0` per open saved file (gutter and minimap marks, +/~/− counts), `blame --porcelain` for the caret line of saved, clean files. The Changes tab reads `diff -M HEAD` for the selected file (untracked files, or a repository with no commits, diff against `/dev/null`) and `Git.parseDiff` turns it into rows with old/new line numbers.
- The only writes are the user's own hunk actions. Stage runs `git apply --cached --unidiff-zero` on the single hunk, or `git add` for an untracked file. Discard runs `git apply --reverse` after a confirmation. Both require the document to be saved first. Nothing commits, checks out, stashes or edits config.
- `GitWatcher` watches the git directory, `refs/heads` and remote refs, and debounces events by 350 ms into one refresh, so commits and checkouts made in the terminal show up. Status also refreshes on app activation and when the terminal is hidden.

## Terminal

`TerminalSession` owns one SwiftTerm `LocalProcessTerminalView` running the user's login shell. A fixed `/bin/sh` wrapper verifies the `cd` before `exec`. `ENV`, `BASH_ENV`, `SHELLOPTS`, `BASHOPTS`, `CDPATH` and `PROMPT_COMMAND` are removed from the environment; `TERM=xterm-256color` and `HISTFILE=/dev/null` are set. Scrollback is 1,000 lines in memory. OSC 52 and kitty clipboard access are denied. Stop sends signals only to the owned direct child after verifying its process group and session. Tabs can be split into two panes, renamed, pinned and reordered.

- Links: `TerminalLink.file` resolves `path`, `path:line` or `path:line:column` (relative, `~/`, absolute or `file://`) to an existing regular file and opens it in the editor. Relative paths resolve against the shell's local OSC 7 directory, or else the start folder. Anything else goes to SwiftTerm's checked `openDefault()`. SwiftTerm does not detect bare names without a slash.
- Drops: dropped files become shell-quoted paths through SwiftTerm's paste path.
- Colors: background and foreground come from the theme palette. The theme file's `ansi` list supplies the 16 ANSI colors. The caret uses the accent color and the selection an accent/background blend. `minimumContrastRatio` is 4.5. The palette is installed once per theme and appearance.

## Document viewers

`PreviewPlugin.render` returns a `PreviewOutput`: `markdown`, `html`, `mermaid`, `drawio` or `table`. Registered viewers: Markdown, HTML/SVG, Mermaid, draw.io, CSV and Parquet. PNG/JPG/JPEG are handled by the document viewer. Renders are debounced by 500 ms, guarded by revision and stopped while the preview is hidden. A preview tab shares its source document's unsaved text.

- Markdown, Mermaid and Parquet use a non-persistent `WKWebView` loading the bundled `index.html`. Rendered content has scripts, images and links disabled, and a 15 s watchdog reports hangs. Mermaid (Pele) is limited to 50,000 characters and 500 edges per diagram; math (Temml) to 10,000 characters with `maxExpand` 1000.
- HTML/SVG renders in a sandboxed `srcdoc` iframe under a CSP that blocks network, frames and objects. Scripts run only after explicit consent. Relative local stylesheets inside the document's folder are inlined: at most 8 files, 512 KB each, 1 MB in total.
- draw.io is drawn natively (SwiftUI canvas), with input up to 10 MB and inflated XML up to 20 MB.
- CSV is a native table of up to 10,000 rows. Parquet files up to 32 MiB are passed to WebKit as bytes and preview 500 rows × 64 columns.
- Markdown, Mermaid, Parquet, HTML/SVG, image and draw.io views zoom with pinch or Command/Control-scroll.

## Appearance and settings

Themes are JSON files, one per theme, loaded by `ThemeStore` (`Appearance/Theme.swift`) into `EditorTheme` values. Ten ship in the app's `Themes` resource folder (System, Ocean, Dusk, Forest, Catppuccin, Dracula, Nord, Gruvbox, Tokyo Night, One). Users add their own in `~/Library/Application Support/Shibui/Themes/`; a user theme with the same `name` replaces a bundled one. Format: `name`, plus `light` and/or `dark` (a missing one falls back to the other), each with hex `editor`, `text`, `accent`, `surface`, a `syntax` map of 7 roles (keyword, string, number, type, attribute, call, comment) and 16 hex `ansi` colors. Syntax colors may instead name one of 17 macOS system colors, resolved through a fixed table. Files are untrusted: only regular `.json` files up to 64 KB, opened without following symlinks; palette and ANSI values must be exactly 6 hex digits because they are written into preview HTML/CSS. Invalid files are skipped and listed in Settings. The store loads at launch and reloads on app activation and from Settings; a theme that changes under the same name repaints the editor, terminal, Changes diff and previews. The selected theme's name stays in `editor.theme`; an unknown name falls back to System.

One `ThemePalette` (editor, text, accent, surface) feeds the editor, terminal, previews and shell. The shell (navigator and tab strip) uses a behind-window material with a theme tint (0–0.6, default 0.2); content cards are opaque. Reduce Transparency and Increase Contrast are respected.

Preference keys (`UserDefaults`): `appearance.mode`, `appearance.glass` (translucent window), `appearance.shellTint`, `editor.theme`, `editor.font`, `editor.size`, `editor.tabWidth`, `editor.wrap`, `navigator.openEditorsExpanded`, `navigator.changesExpanded`. Recent files and folders (10 each) are stored as normalized paths. Settings stay in `UserDefaults` (domain `sito.kei.shibui`). On first launch, `SettingsMigration` copies these keys once from the former `sito.kei.swifter` domain, without changing it; a value already set in the new domain wins, and window frames are not copied.
