# Shibui design baseline

Baseline: commit `89190a0`, 2026-12-01. These documents describe the product as it is implemented at that commit. Earlier directions (agent orchestration, SwiftUI build preview, session dashboards, Xcode project parsing) were dropped and their documents removed; they remain in git history. No pending or in-progress work is tracked here. New work starts from this baseline and is logged in [current-change](../current-change.md).

## Product

A native macOS code reader and editor for developers who mostly work through coding-agent CLIs: open a folder, read highlighted code, see what changed in git, run the agent in the built-in terminal and jump from its output to the code. It starts empty and stays light: no compiler, language server, background indexer or agent observer.

In scope: file/folder navigation, lexical highlighting, editing with multiple selections, Quick Open, workspace search, git status/marks/blame with per-hunk stage and discard, a Changes tab with per-file diffs, a multi-tab terminal, and offline document viewers (Markdown, Mermaid, draw.io, CSV, Parquet, HTML/SVG, images).

Out of scope: agent detection or orchestration, compiling or running project code, semantic code intelligence, commit, branch or history UI, sandboxing the terminal.

## Documents

1. [Technical overview](./technical/overview.md): platform, source layout, ownership, and the contracts and limits of each subsystem.
2. [UI/UX design](./ui-ux/design.md): layout, interactions, appearance and accessibility.
3. [Verification](./technical/verification.md): build, test, package and memory procedures, baseline evidence and known limitations.
