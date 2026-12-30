import SwiftUI

struct GoToLineView: View {
    let go: (String) -> Void
    let dismiss: () -> Void
    @State private var value = ""
    @FocusState private var focused: Bool
    private var valid: Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy { (Int($0.trimmingCharacters(in: .whitespaces)) ?? 0) > 0 }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to Line").font(.headline)
            TextField("Line or line:column", text: $value).focused($focused)
                .textFieldStyle(.roundedBorder).onSubmit { if valid { go(value) } }
            HStack {
                Spacer()
                Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                Button("Go") { go(value) }.disabled(!valid).keyboardShortcut(.defaultAction)
            }
            KeyHints(hints: [("↩", "go"), ("esc", "cancel")]).padding(.horizontal, -12)
        }.padding(20).frame(width: 300).onAppear { focused = true }
    }
}

enum WorkspaceFiles {
    /// File URLs in tree order, deduplicated by standardized path.
    static func flatten(_ nodes: [ProjectNode]) -> [URL] {
        var seen = Set<String>()
        var files: [URL] = []
        func visit(_ nodes: [ProjectNode]) {
            for node in nodes {
                if let children = node.children {
                    visit(children)
                } else if let url = node.url, seen.insert(url.standardizedFileURL.path).inserted {
                    files.append(url)
                }
            }
        }
        visit(nodes)
        return files
    }

    /// Path relative to `root` when `root` contains the file; otherwise the standardized absolute path.
    static func relativePath(_ url: URL, root: URL?) -> String {
        let path = url.standardizedFileURL.path
        guard let root else { return path }
        var base = root.standardizedFileURL.path
        if !base.hasSuffix("/") { base += "/" }
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }
}

enum FuzzyMatch {
    private static let separators = Set("/_-. ".unicodeScalars)

    /// Case-insensitive subsequence score; nil when the query is not a subsequence of the path.
    static func score(query: String, path: String) -> Int? {
        let needle = query.unicodeScalars.filter { !$0.properties.isWhitespace }.map(fold)
        guard !needle.isEmpty else { return 0 }
        let original = Array(path.unicodeScalars)
        let haystack = original.map(fold)
        let n = haystack.count, m = needle.count
        guard m <= n else { return nil }
        var matched = 0
        for scalar in haystack where matched < m && scalar == needle[matched] { matched += 1 }
        guard matched == m else { return nil }

        let nameStart = (original.lastIndex(of: "/") ?? -1) + 1
        let bonus = (0..<n).map { j -> Int in
            var value = j >= nameStart ? 2 : 0
            if j == nameStart { value += 10 }
            guard j > 0 else { return value + 8 }
            let previous = original[j - 1], current = original[j]
            if separators.contains(previous) { value += 8 }
            else if previous.properties.isLowercase && current.properties.isUppercase { value += 7 }
            else if !isDigit(previous) && isDigit(current) { value += 4 }
            return value
        }

        // DP: row[j] = best score with the current query char matched at path index j.
        let none = Int.min / 2
        var previousRow = [Int](repeating: none, count: n)
        var row = previousRow
        for i in 0..<m {
            var bestBefore = i == 0 ? 0 : none
            for j in 0..<n {
                var value = none
                if haystack[j] == needle[i] {
                    let contiguous = i > 0 && j > 0 && previousRow[j - 1] > none ? previousRow[j - 1] + 6 : none
                    let base = max(bestBefore, contiguous)
                    if base > none { value = base + 1 + bonus[j] }
                }
                row[j] = value
                if i > 0 { bestBefore = max(bestBefore, previousRow[j]) }
            }
            swap(&previousRow, &row)
        }
        let best = previousRow.max() ?? none
        return best > none ? best : nil
    }

    static func rank(query: String, files: [URL], root: URL?, limit: Int) -> [URL] {
        let scored = files.compactMap { url -> (url: URL, path: String, score: Int)? in
            let path = WorkspaceFiles.relativePath(url, root: root)
            return score(query: query, path: path).map { (url, path, $0) }
        }
        let sorted = scored.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.path.count != $1.path.count { return $0.path.count < $1.path.count }
            return $0.path < $1.path
        }
        return sorted.prefix(max(0, limit)).map(\.url)
    }

    private static func fold(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.isASCII {
            return scalar.value >= 65 && scalar.value <= 90 ? Unicode.Scalar(scalar.value + 32)! : scalar
        }
        return scalar.properties.lowercaseMapping.unicodeScalars.first ?? scalar
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 48 && scalar.value <= 57 }
}

struct QuickOpenView: View {
    let files: [URL]
    let root: URL?
    let open: (URL) -> Void
    let dismiss: () -> Void

    @State private var query = ""
    @State private var selection = 0
    @FocusState private var fieldFocused: Bool

    init(files: [URL], root: URL?, open: @escaping (URL) -> Void, dismiss: @escaping () -> Void) {
        self.files = files
        self.root = root
        self.open = open
        self.dismiss = dismiss
    }

    var body: some View {
        let results = FuzzyMatch.rank(query: query, files: files, root: root, limit: 50)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search files by name", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .accessibilityLabel("Quick Open file name")
                    .onSubmit { choose(results) }
                    .onKeyPress(.downArrow) {
                        selection = min(selection + 1, max(results.count - 1, 0))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selection = max(selection - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        dismiss()
                        return .handled
                    }
            }
            .padding(12)
            Divider()
            if results.isEmpty {
                Text(files.isEmpty ? "No files in workspace" : "No matching files")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element) { index, url in
                                row(url, selected: index == selection)
                                    .id(index)
                                    .onTapGesture { open(url) }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selection) { _, value in proxy.scrollTo(value) }
                }
            }
            Divider()
            KeyHints(hints: [("↑↓", "move"), ("↩", "open"), ("esc", "close")])
        }
        .frame(width: 560, height: 420)
        // Presented as a sheet, which already gets the system Liquid Glass/sheet material;
        // a custom glass layer here would be glass on glass.
        .onAppear { fieldFocused = true }
        .onChange(of: query) { selection = 0 }
        .onExitCommand(perform: dismiss)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Open")
    }

    private func choose(_ results: [URL]) {
        guard results.indices.contains(selection) else { return }
        open(results[selection])
    }

    private func row(_ url: URL, selected: Bool) -> some View {
        let relative = WorkspaceFiles.relativePath(url, root: root)
        let directory = (relative as NSString).deletingLastPathComponent
        return HStack(spacing: 8) {
            FileTypeIcon(url: url)
            Text(url.lastPathComponent).lineLimit(1)
            Text(directory)
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(directory.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent), \(directory)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
