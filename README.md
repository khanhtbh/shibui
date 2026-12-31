# Shibui

Shibui (渋い) is a quiet, native macOS code reader and editor. It opens folders as workspaces and does not start a compiler, language server, indexer, or agent in the background.

### Feature highlights

![Shibui code navigation and editing](docs/screenshots/shibui-editor.png)

![Shibui terminal workspace](docs/screenshots/shibui-terminal.png)

![Shibui Git Changes view](docs/screenshots/shibui-changes.png)

## A practical workflow

1. **Open a folder as a workspace.** Start with `Option-Command-O`, or use the welcome screen to resume a recent folder. Keep related files and terminals in the same workspace.
2. **Find before you browse.** Use Quick Open (`Command-P`) for a known file, workspace search (`Command-Shift-F`) for a symbol or string, and Go to Line (`Command-L`) for a precise jump.
3. **Edit in small passes.** Use multiple cursors for repeated changes, save with `Command-S`, and let the editor preserve each document's undo and scroll state.
4. **Run tools in a terminal tab.** Open a terminal when you need a command, test, formatter, or agent. Split panes only when the second process helps the task; Shibui does not run tools in the background for you.
5. **Review before you finish.** Open Changes (`Control-Shift-G`) to inspect the diff, stage or discard hunks, and open changed files at their diff lines.
6. **Preview what you are sharing.** Use Preview for Markdown, diagrams, tables, web documents, and media; source files remain ordinary files and are never compiled just to open them.

The intended loop is **open, find, edit, run, review, preview**. Keep the workspace quiet between steps and make background terminal attention visible only when it needs a decision.

```mermaid
flowchart LR
    A[Open a workspace] --> B[Find a file or symbol]
    B --> C[Edit in small passes]
    C --> D[Run tools in a terminal]
    D --> E[Review Git Changes]
    E --> F[Preview the result]
    F --> B
```


## What it does

- **Read and edit code** with lexical syntax highlighting, logical line numbers, sticky scope headers, a code map, multiple cursors, native find/replace, and per-document undo and scroll state.
- **Workspaces** keep folders, open documents, terminals, and editor state together in one window. Use the workspace sidebar or bottom bar to switch between them.
- **Integrated terminals** run the local login shell in terminal tabs. Tabs can be renamed, pinned, reordered, split, and resized. Terminal status, bell, and supported OSC notifications show when a background terminal needs attention.
- **Git support** shows branch state, file badges, gutter changes, and a Changes view with diff, stage, discard, and open-file actions.
- **Optional previews** render Markdown, Mermaid, math, draw.io, CSV, Parquet, HTML, SVG, and images. PDF, audio/video, and SQLite files have read-only viewers.
- **Navigation** includes Quick Open, workspace search, Go to Line, a command palette, recent folders and files, and `shibui <file>[:line[:col]]` from a Shibui terminal.
- **Themes and appearance** include system, light, dark, translucent-window, font, indentation, wrapping, and bundled color themes. Custom themes can be added as JSON files.

Shibui is deliberately not an IDE: highlighting is lexical rather than compiler-backed, search does not include unsaved buffers, and there is no project-file parsing, build system, simulator hosting, or automatic agent orchestration.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Quick Open | Command-P |
| Find in Workspace | Command-Shift-F |
| Go to Line | Command-L |
| Find in File | Command-F |
| Replace in File | Command-Option-F |
| Open File / Open Folder as Workspace | Command-O / Option-Command-O |
| Open Folder in New Window | Shift-Option-Command-O |
| New Terminal Tab | Control-Shift-Backtick |
| Command Palette | Command-K |
| Changes | Control-Shift-G |
| Select Tab 1-8 / Last Tab | Command-1 to Command-8 / Command-9 |
| Select Workspace 1-9 | Control-Command-1 to Control-Command-9 |
| Next / Previous Workspace | Control-Command-] / Control-Command-[ |
| Show or Hide Files | Option-Command-S |

## Build and test

**Requirements:** macOS 14 or later and Xcode with Swift 6.2 or later. SwiftTerm is pinned in the Xcode package lock.

Run the test suite:

```bash
xcodebuild -project Shibui.xcodeproj -scheme Shibui \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/shibui test -quiet
```

Build and launch a Release app in `dist/`:

```bash
bash scripts/package-app.sh
open dist/Shibui.app
```

For day-to-day builds:

```bash
bash scripts/build.sh
```

Build the renderer separately:

```bash
cd Renderer
npm ci
npm run build
```

## App icon

Regenerate the icon source and ICNS file with:

```bash
swift scripts/generate-icon.swift .build/icon-art/Shibui.iconset
iconutil -c icns .build/icon-art/Shibui.iconset -o Shibui/Resources/Icons/Shibui.icns
```

## Project notes

- `docs/design/README.md` contains the design baseline.
- `docs/current-change.md` records recent changes and verification notes.
- Shibui and SwiftTerm are distributed under their respective license terms; bundled theme notices are included with the app.
