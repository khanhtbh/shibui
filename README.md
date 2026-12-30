# Shibui

*Shibui* (渋い) is the Japanese aesthetic of simple, subtle, unobtrusive beauty. Formerly named Swifter.

A native macOS code reader and editor with syntax highlighting and an integrated multi-tab terminal. The app starts empty; opening source does not start a compiler, agent observer or background language server.

- Lightweight: no indexer, language server or project-file parsing. Open a folder and read.
- Syntax highlighting for Swift, Python, TypeScript, Rust, C/C++ and more, with a code map, sticky scope headers and multiple cursors.
- Terminal tabs in the same window as your documents.
- Git badges, gutter change marks, hunk stage/discard and a Changes view.
- Offline previews: Markdown (with Mermaid and math), draw.io, CSV, Parquet, HTML/SVG and images.
- Ten themes, translucent window chrome, light and dark.

| Editor | Terminal |
|---|---|
| ![Editor with code map](docs/screenshots/code-tab.png) | ![Terminal tab](docs/screenshots/terminal-tab.png) |

## Read and edit

- File/folder navigation only, compact left-aligned tabs, per-document undo and scroll state. No Xcode/project metadata or manifest parsing; project bundles are ordinary directories.
- Lexical highlighting for Swift, Python, JavaScript/TypeScript, Java, Kotlin, Dart, C/C++, C#, Rust, SQL, shell, PowerShell and common document/configuration formats.
- Logical line numbers, brace-based sticky scope headers and a syntax-colored code map. Scope detection is not compiler-backed and does not infer indentation scopes.
- Native find/replace, indentation, line comments and newline indentation.
- Multiple windows, each with its own folder, documents and terminals (New Window: Command-Shift-N). File > Open Recent lists recent folders and files; the empty editor and navigator offer them too. A file or folder already open in another window is brought forward instead of opened twice.
- Git: branch and ahead/behind, M/A/D/R/U file badges, gutter and minimap change marks, a Changes tab (⌃⇧G, or **+** › Changes) listing every changed file beside its diff against HEAD, with Open in New Tab and double-click to open at a line, per-file +/~/− counts and blame for the caret line. Uses `/usr/bin/git`; hidden outside repositories. Hover a changed run in the gutter to stage or discard that hunk (saved files only; discard asks first). No commit or history UI.
- Multiple selections: Option-click adds a caret; Command-D selects the word then its next occurrence; Control-Shift-Up/Down adds a caret above/below. Typing, plain-text paste, deletion, Tab and newline apply across selections. Escape collapses to the primary selection. Indent/outdent/comment actions currently operate on the primary selection.
- Theme, font, size, indentation, wrapping and translucent-window settings. Browser-style tabs merge into a single document card that holds the editor and preview side by side. The sidebar and tab bar are frosted so your desktop's colour shows through, with an adjustable theme tint. A System/Light/Dark appearance setting is available. Accessibility transparency preferences take precedence and make the window opaque.
- Catppuccin, Dracula, Nord, Gruvbox, Tokyo Night and One join System, Ocean, Dusk and Forest. Named palettes follow appearance and include matching syntax colors; Nord light syntax is adapted for readable contrast. MIT attribution is bundled with the app.
- Swift highlighting handles nested block comments and raw/multiline strings; numeric highlighting covers hexadecimal, binary, octal and exponents. HTML/SVG tags and comments receive distinct colors. Highlighting is lexical, not semantic; interpolation expressions remain string-colored.
- External edits reload clean open files; dirty buffers are preserved with explicit conflict/reload handling. Saving rejects a changed disk baseline.

## Navigate

| Action | Shortcut |
|---|---|
| Quick Open | Command-P |
| Find in Workspace | Command-Shift-F |
| Go to Line / line:column | Command-L |
| Find in file | Command-F |
| Replace in file | Command-Option-F |
| New file / Save / Close tab | Command-N / Command-S / Command-W |
| Open file / Open folder | Command-O / Command-Option-O |
| New terminal tab | ⌃⇧` |
| Split terminal right | ⌘D |
| Split terminal pane (direction menu) | — |
| Editor / terminal focus | Control-backtick |
| Toggle document preview | Command-Shift-P |
| Command palette (menu commands, live theme preview) | Command-K |
| Go to tab 1–8 / last tab | Command-1…8 / Command-9 |

Quick Open ranks filenames and relative paths. Workspace search covers files currently indexed in the navigator, reads saved UTF-8 disk contents off the main thread, supports case/whole-word/line-local regex options, and reports skipped files. Results stop at 2,000 matches with a visible notice. Click a result to open its line/column. Folder indexing skips symlinks and generated/dependency folders (`.git`, `.build`, `node_modules`, `build`, `dist`, `target`, `Pods`, `DerivedData`, `.venv` and similar), has no entry limit and stops at 32 levels deep. Files added outside the app appear automatically. Search is not a semantic index and does not search unsaved buffers.

## Terminal

Open a local login shell in the workspace (or home directory when none is open). Use **+ ▾** in the tab strip to create a file or terminal. Right-click a tab to pin or unpin it, and drag tabs to reorder within the pinned or unpinned group. Switching tabs keeps the shell running. Terminals can be renamed or split side by side. Closing active terminals asks first; cleanup is best effort and detached processes may survive. Shells are not automatically restarted; with Settings › When opening a new window › **Last session**, the next launch reopens each window's folder, files (each at its saved caret) and new shells in each terminal's last folder. Old processes and scrollback are not restored. Terminal tabs take the shell's title (OSC 0/2) unless renamed, and show `✘ N` when the last command failed and its run time when it took 2 s or more (needs shell prompt integration emitting OSC 133;C/D), or `✘ N` when the shell exited non-zero. Run `shibui <file>[:line[:col]]` in a Shibui terminal to open a file in that window; the helper is written to `~/Library/Application Support/Shibui/bin` and added to the shell's `PATH`, and requests carry a per-shell token so printed output cannot forge them. Shibui retains at most 1,000 scrollback lines in memory, discarded on shell exit or tab close; shell/CLI configuration may independently keep its own history. Command-click a file path in terminal output (`src/app.swift:42:7`, `./x.py:3`, absolute or `file://`) to open it in the editor at that line; URLs and folders use SwiftTerm's checked default opener. Relative paths resolve against the shell's OSC 7 directory, else the terminal's start folder. Bare names without a slash (`main.swift:3`) are not detected. Terminal colours follow the editor theme's ANSI palette (Catppuccin, Dracula, Nord, Gruvbox, Tokyo Night and One use their upstream terminal palettes; System, Ocean, Dusk and Forest share one set), and colours below 4.5:1 contrast are lifted.

There is no agent detection, orchestration, activity timeline, task history or provider integration. Any installed CLI can be run manually as in an ordinary terminal. Shell startup files run normally; the terminal is not a sandbox.

## Optional document viewers

Choose **Preview** for a split view or **Preview in New Tab** to see only the rendered document. The preview tab shares unsaved changes with its source. Switching tabs or windows does not re-render: the preview stays loaded, re-renders 0.5 s after typing stops while it is on screen, and catches up after 2 s idle while its preview tab is in the background. Preview supports Markdown, Mermaid (`.mmd`, `.mermaid`), multi-page draw.io, CSV, Parquet, HTML/SVG and PNG/JPG/JPEG. PDF (PDFKit), audio/video (`.mp4 .mov .m4v .mp3 .m4a .wav .aiff`, AVKit) and SQLite (`.sqlite .sqlite3 .db`) open as read-only viewer tabs. The SQLite browser lists tables and runs one read-only statement at a time (`query_only`, read-only connection, first 500 rows, 5 s limit). Draw.io supports compressed and plain pages drawn natively with draw.io's default styles: common shapes, swimlanes, embedded images (such as AWS icons), label alignment and wrapping, fixed connection points, arrowheads, dashes and the page background. Stencil-library shapes, remote images, HTML-formatted labels and draw.io's edge routing around shapes are not reproduced. CSV displays up to 10,000 rows; Parquet opens read-only and previews up to 500 rows and 64 columns from files up to 32 MiB. Standalone Mermaid files and Mermaid blocks in Markdown render offline with the bundled [Pele](https://github.com/obsidianmd/pele) renderer; diagram scripts, images and links are disabled. Markdown also renders `$inline$`, `$$block$$` and `` ```math `` formulas as MathML. A Mermaid block that cannot be parsed shows its error in place and the rest of the document still renders. Pinch, or scroll with Command or Control held, to zoom Markdown, Mermaid, Parquet, HTML/SVG, image and draw.io previews. HTML previews support inline CSS and relative `.css` stylesheets in the document’s directory or its subdirectories. Remote stylesheets and nested imports are blocked. HTML scripts are initially blocked; enabling them requires explicit consent and retains network/local-file/navigation restrictions. Code files have no build preview. SwiftUI compilation, simulator hosting and agent-era review surfaces have been removed.

No artificial editor file-size cutoff is imposed, but available memory and renderer limits still apply. Large-file performance is not guaranteed. Multi-cursor undo currently retains a text snapshot per grouped edit; single-caret editing uses native undo.

## App icon

Original blue-violet code-chevrons/caret artwork is bundled as an ICNS with standard macOS sizes. Regenerate with `swift scripts/generate-icon.swift .build/icon-art/Shibui.iconset`, then `iconutil -c icns .build/icon-art/Shibui.iconset -o Shibui/Resources/Icons/Shibui.icns`. It is a static compatibility icon, not a layered Icon Composer asset.

## Build and test

**Requirements:** macOS 14+ and Xcode with Swift 6.2+ (SwiftTerm requirement). Verified locally with Swift 6.4.2/macOS 27.2.1. SwiftTerm is MIT-licensed and pinned in the Xcode package lock. Xcode may ask you to approve its build-info plugin; no plugin validation bypass is configured.

1. Clone and enter the repo:
   ```bash
   git clone git@github.com:khanhtbh/shibui.git && cd shibui
   ```
2. Run the tests:
   ```bash
   xcodebuild -project Shibui.xcodeproj -scheme Shibui \
     -destination 'platform=macOS,arch=arm64' \
     -derivedDataPath .build/shibui test -quiet
   ```
3. Build a Release app into `dist/` and launch it:
   ```bash
   bash scripts/package-app.sh
   open dist/Shibui.app
   ```
   To install it, copy `dist/Shibui.app` to `/Applications`.

For day-to-day work, `scripts/build.sh` builds a Debug app and launches a separate instance (so an older copy cannot hide your changes); `scripts/build.sh test` runs the tests and `scripts/build.sh release` runs the packaging step above.

You can also open `Shibui.xcodeproj` in Xcode and run the **Shibui** scheme (⌘R).

**Preview renderer (optional).** The bundled Markdown/Parquet renderer in `Shibui/Resources/Markdown/` is committed prebuilt. Rebuild it only if you change `Renderer/`. This needs Node.js:

```bash
cd Renderer && npm ci && npm run build
```

Design baseline (commit `89190a0`): [design documentation](docs/design/README.md). Changes since the baseline: [current-change](docs/current-change.md).
