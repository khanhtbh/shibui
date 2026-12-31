# UI/UX design

Baseline `89190a0` (2026-12-01). Describes the implemented experience.

## Main journey

Open a folder → Quick Open or search → read highlighted code → edit and save → run commands or a coding agent in the terminal → Command-click a path in its output to jump to the code → review what changed in the Changes tab (file list and diff), the gutter and the minimap → stage or discard a hunk.

## Window layout

- **Shell:** the navigator and tab strip sit on a frosted, theme-tinted backdrop. Content cards (editor, preview, terminal) are opaque, with rounded corners and a soft layered shadow. Code is never drawn over a translucent surface.
- **Tab strip:** sidebar toggle, browser-style tabs (the selected tab merges into the card below it), and a **+** menu (New File, New Terminal Tab). Empty strip space drags the window, and double-click there follows the system title-bar setting. Tabs can be pinned and reordered by dragging within their pinned/unpinned group; the cursor shows a closed hand while dragging. ⌃Tab / ⌃⇧Tab cycle to the next / previous tab, wrapping at the ends. Tabs never pass the editor card's trailing edge. With many tabs they share the width down to 96pt, then unselected tabs go icon-only (title in the tooltip, dot for unsaved/attention) and split the width the selected tab (160pt, with title) leaves, so the strip never shows a gap while tabs are compressed, and only then does the strip scroll (trackpad/wheel, selected tab kept in view, edge fade where more tabs are hidden).
- **Document card:** the editor, plus an optional preview beside it, separated by a hairline and a resize handle. External-change banners and the git status bar (branch, +/~/− counts, blame for the caret line) live inside the card.
- **Changes:** one Changes tab (⌃⇧G, View › Show Changes, or **+** › Changes) covers the document card. Left: every file git reports changed (folder, badge, count). Right: its diff against HEAD with old/new line numbers, +/− rows tinted green and red, and syntax colors. Open in New Tab (header button or row context menu) opens the file in an editor tab; double-clicking a diff line opens it at that line. The diff reloads when git state changes. Deleted files show their diff but don't open.
- **Terminal:** terminal tabs cover the document card. Right-click a terminal pane to split right, left, up or down; each pane has its own focus and close controls. Split Right is also available as ⌘D. ⌘W closes the focused pane (the last one closes the tab); the tab’s close button closes all its panes.
- **Empty state:** the app icon, then workflow actions. Without a folder: Open Folder as Workspace, New Terminal, Open File, and up to four recent folders to resume plus recent files. With a folder: New Terminal, Go to File, Search in Folder, Review N Changed Files when git reports changes, and recent files.

## Navigator

Header: folder name and git branch with ahead/behind. Then a file filter, OPEN EDITORS (collapsible) and FILES (tree). Rows carry M/A/D/R/U/! badges; the letter carries the meaning, not only the color, and VoiceOver reads the full word. The open file has a soft selection fill. Right-click (or Control-click) outlines the row the menu acts on in the accent color until the menu closes. Folders toggle on a double click of the label or a click on the chevron.

## Editor

Line numbers, git bars (blue modified, green added, red wedge removed), sticky scope headers and a minimap. Hovering over a changed run in the gutter shows Stage and Discard buttons, which are also in the context menu; discard asks first. Multiple selections: Option-click, Command-D and Control-Shift-Up/Down; Escape collapses to the primary selection.

## Terminal

The terminal follows the editor theme: palette background and text, theme ANSI colors, an accent caret and an accent-tinted selection. Colors below 4.5:1 contrast are lifted. Command-click opens file paths in the editor at their line, and other links in their default app. Dropping files types their quoted paths. Closing a running terminal asks first.

## Previews

**Preview** opens a split view; **Preview in New Tab** shows only the rendered document. Both come from the context menus and the View menu. Markdown, Mermaid, draw.io, CSV, Parquet, HTML/SVG and images are supported. Errors show in place (an invalid Mermaid block does not blank the document). Pinch or Command/Control-scroll to zoom.

## Keyboard

| Action | Shortcut |
|---|---|
| New file / New window | ⌘N / ⇧⌘N |
| Open file / Open folder / Open folder in new window | ⌘O / ⌥⌘O / ⇧⌥⌘O |
| Save / Close tab (or window when empty) | ⌘S / ⌘W |
| Quick Open / Find in workspace | ⌘P / ⇧⌘F |
| Find / Go to line | ⌘F / ⌘L |
| Next occurrence / Caret above / Caret below | ⌘D / ⌃⇧↑ / ⌃⇧↓ |
| Indent / Outdent / Toggle comment | ⌘] / ⌘[ / ⌘/ |
| New terminal tab | ⌃⇧\` |
| Split terminal pane | ⌥⌘\\ |
| Show/hide preview / Show/hide navigator | ⇧⌘P / ⌥⌘S |
| Show Changes | ⌃⇧G |

## Appearance

Settings have three tabs:

- **Appearance:** System, Light or Dark; Translucent window; Theme tint.
- **Theme:** the bundled and user themes, each with light and dark variants. **Open Themes Folder** creates and opens the user themes folder; **Reload Themes** rereads it (also done whenever the app becomes active). Files that fail to load are listed in red with the reason.
- **Editor:** font family (installed fonts only), size 10–32 pt, indentation of 2, 4 or 8 spaces, and line wrapping.

The system Liquid Glass setting, Reduce Transparency and Increase Contrast take precedence. The app icon follows the workflow: a frosted shell with a workspace rail, an editor card and a dark terminal card in front with a prompt; generated by `scripts/generate-icon.swift`, shipped as a static ICNS.
