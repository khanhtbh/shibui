import AppKit
import SwiftUI

/// ⌘K: every enabled menu command plus the themes, fuzzy-searched. Commands come from the live
/// menu bar, so the palette never needs its own list or shortcuts.
struct CommandPaletteItem: Identifiable, Hashable {
    enum Action: Hashable { case menu(path: [Int]), theme(String) }
    let title: String
    let shortcut: String
    let action: Action
    var id: String { title }

    /// Enabled, actionable leaf items of `menu`, titled "Menu › Item". `path` indexes from the main menu.
    @MainActor static func commands(in menu: NSMenu, prefix: String = "", path: [Int] = []) -> [CommandPaletteItem] {
        menu.update() // runs validation so isEnabled is current
        return menu.items.enumerated().flatMap { index, item -> [CommandPaletteItem] in
            guard !item.isSeparatorItem, !item.isHidden, item.isEnabled, !item.title.isEmpty else { return [] }
            let title = prefix.isEmpty ? item.title : prefix + " › " + item.title
            if let submenu = item.submenu {
                // Top-level menus contribute their name only as a prefix; the app menu ("Shibui") and Services are skipped.
                if path.isEmpty && index == 0 || item.title == "Services" { return [] }
                return commands(in: submenu, prefix: path.isEmpty ? item.title : title, path: path + [index])
            }
            guard !item.title.hasPrefix("Command Palette") else { return [] }
            return [CommandPaletteItem(title: title, shortcut: shortcut(item), action: .menu(path: path + [index]))]
        }
    }

    @MainActor static func perform(_ path: [Int]) {
        var menu = NSApp.mainMenu
        for index in path.dropLast() { menu = menu?.items[safe: index]?.submenu }
        guard let menu, let last = path.last, menu.items.indices.contains(last) else { return }
        menu.update()
        if menu.items[last].isEnabled { menu.performActionForItem(at: last) }
    }

    static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let m = item.keyEquivalentModifierMask
        let key: String = switch item.keyEquivalent {
        case "\u{F700}": "↑"
        case "\u{F701}": "↓"
        case "\r": "↩"
        default: item.keyEquivalent.uppercased()
        }
        return (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "")
            + (m.contains(.command) ? "⌘" : "") + key
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct CommandPaletteView: View {
    let items: [CommandPaletteItem]
    let dismiss: () -> Void
    @AppStorage("editor.theme") private var theme = "System"
    @State private var original: String?
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var fieldFocused: Bool

    private var results: [CommandPaletteItem] {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return items }
        return items.compactMap { item in FuzzyMatch.score(query: words, path: item.title).map { (item, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }.map(\.0)
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "command").foregroundStyle(.secondary)
                TextField("Run a command or pick a theme", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($fieldFocused)
                    .accessibilityLabel("Command")
                    .onSubmit { choose(results) }
                    .onKeyPress(.downArrow) { move(1, results); return .handled }
                    .onKeyPress(.upArrow) { move(-1, results); return .handled }
                    .onKeyPress(.escape) { cancel(); return .handled }
            }.padding(12)
            Divider()
            if results.isEmpty {
                Text("No matching commands").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element) { index, item in
                                row(item, selected: index == selection).id(index)
                                    .onTapGesture { selection = index; choose(results) }
                            }
                        }.padding(6)
                    }.onChange(of: selection) { _, value in proxy.scrollTo(value) }
                }
            }
            Divider()
            KeyHints(hints: [("↑↓", "move · themes preview"), ("↩", "run"), ("esc", "close")])
        }
        .frame(width: 560, height: 420)
        .onAppear { original = theme; fieldFocused = true; preview(results) }
        .onChange(of: query) { selection = 0; preview(self.results) }
        .onChange(of: selection) { preview(self.results) }
        .onExitCommand(perform: cancel)
        .accessibilityElement(children: .contain).accessibilityLabel("Command Palette")
    }

    private func move(_ delta: Int, _ results: [CommandPaletteItem]) {
        selection = min(max(selection + delta, 0), max(results.count - 1, 0))
    }

    /// Highlighting a theme shows it at once; anything else puts the starting theme back.
    private func preview(_ results: [CommandPaletteItem]) {
        guard let original else { return }
        if case .theme(let name) = results[safe: selection]?.action { theme = name } else if theme != original { theme = original }
    }

    private func cancel() {
        if let original { theme = original }
        dismiss()
    }

    private func choose(_ results: [CommandPaletteItem]) {
        guard let item = results[safe: selection] else { return }
        switch item.action {
        case .theme(let name): theme = name; dismiss()
        case .menu(let path):
            if let original { theme = original }
            dismiss()
            // After the sheet closes, so the command acts on the window it was opened from.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CommandPaletteItem.perform(path) }
        }
    }

    private func row(_ item: CommandPaletteItem, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.title).lineLimit(1)
            Spacer(minLength: 8)
            Text(item.shortcut).font(.system(.callout, design: .rounded))
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.shortcut.isEmpty ? item.title : "\(item.title), \(item.shortcut)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Footer of key hints for keyboard-driven pickers: "↑↓ move · ↩ open · esc close".
struct KeyHints: View {
    let hints: [(key: String, label: String)]
    var body: some View {
        HStack(spacing: 14) {
            ForEach(hints, id: \.key) { hint in
                HStack(spacing: 4) {
                    Text(hint.key).font(.caption.weight(.semibold))
                    Text(hint.label).font(.caption)
                }
            }
            Spacer()
        }
        .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
