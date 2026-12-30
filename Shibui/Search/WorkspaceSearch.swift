import SwiftUI
import Darwin

struct SearchMatch: Identifiable, Sendable, Equatable {
    var id: String { "\(url.path):\(line):\(column)" }
    let url: URL
    /// 1-based line number.
    let line: Int
    /// 1-based UTF-16 column within the original line.
    let column: Int
    /// Trimmed line, at most 240 UTF-16 units.
    let preview: String
    /// UTF-16 offsets within `preview`.
    let matchRange: Range<Int>
}

struct SearchOptions: Sendable, Equatable {
    var caseSensitive = false
    var regex = false
    var wholeWord = false
}

struct SearchResult: Sendable, Equatable {
    var matches: [SearchMatch]
    var truncated: Bool
    var skippedFiles: Int

    static let empty = SearchResult(matches: [], truncated: false, skippedFiles: 0)
}

enum WorkspaceSearcher {
    static let previewLimit = 240

    static func search(_ query: String, in files: [URL], options: SearchOptions, limit: Int = 2000) async throws -> SearchResult {
        guard !query.isEmpty else { return .empty }
        let task = Task.detached(priority: .userInitiated) {
            try run(query, files: files, options: options, limit: limit)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func makeExpression(_ query: String, options: SearchOptions) throws -> NSRegularExpression {
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = "\\b(?:\(pattern))\\b" }
        do {
            return try NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive])
        } catch {
            throw ShibuiError.message("Invalid regular expression: \(query)")
        }
    }

    private static func run(_ query: String, files: [URL], options: SearchOptions, limit: Int) throws -> SearchResult {
        let expression = try makeExpression(query, options: options)
        var result = SearchResult.empty
        for url in files {
            try Task.checkCancellation()
            let data: Data
            do { data = try readRegularFile(url) }
            catch is CancellationError { throw CancellationError() }
            catch { result.skippedFiles += 1; continue }
            guard !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) else {
                result.skippedFiles += 1
                continue
            }
            for (index, scalars) in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                try Task.checkCancellation()
                var line = String(scalars)
                if line.hasSuffix("\r") { line.removeLast() }
                let nsLine = line as NSString
                expression.enumerateMatches(in: line, options: [.reportProgress], range: NSRange(location: 0, length: nsLine.length)) { match, _, stop in
                    if Task.isCancelled { stop.pointee = true; return }
                    guard let match, match.range.length > 0 else { return }
                    guard result.matches.count < limit else {
                        result.truncated = true
                        stop.pointee = true
                        return
                    }
                    let (preview, range) = makePreview(nsLine, match: match.range)
                    result.matches.append(SearchMatch(url: url, line: index + 1, column: match.range.location + 1, preview: preview, matchRange: range))
                }
                try Task.checkCancellation()
                if result.truncated { return result }
            }
        }
        return result
    }

    private static func readRegularFile(_ url: URL) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ShibuiError.message("Cannot open \(url.lastPathComponent)") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ShibuiError.message("Search skips nonregular files.")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw ShibuiError.message("Cannot read \(url.lastPathComponent)")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private static func makePreview(_ line: NSString, match: NSRange) -> (String, Range<Int>) {
        let nonSpace = CharacterSet.whitespaces.inverted
        let first = line.rangeOfCharacter(from: nonSpace)
        let last = line.rangeOfCharacter(from: nonSpace, options: .backwards)
        guard first.location != NSNotFound else { return ("", 0..<0) }
        var window = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        if window.length > previewLimit {
            let start = max(window.location, min(match.location - 60, NSMaxRange(window) - previewLimit))
            window = line.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: previewLimit))
            if window.length > previewLimit {
                window = line.rangeOfComposedCharacterSequences(for: NSRange(location: window.location, length: previewLimit - 1))
            }
        }
        let lower = min(max(match.location - window.location, 0), window.length)
        let upper = min(max(NSMaxRange(match) - window.location, lower), window.length)
        return (line.substring(with: window), lower..<upper)
    }
}

struct WorkspaceSearchView: View {
    let files: [URL]
    let root: URL?
    let open: (URL, Int, Int) -> Void
    let dismiss: () -> Void

    @State private var query = ""
    @State private var options = SearchOptions()
    @State private var result = SearchResult.empty
    @State private var searching = false
    @State private var errorText: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var selection = 0
    @FocusState private var fieldFocused: Bool

    init(files: [URL], root: URL?, open: @escaping (URL, Int, Int) -> Void, dismiss: @escaping () -> Void) {
        self.files = files
        self.root = root
        self.open = open
        self.dismiss = dismiss
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            results
            footer
            KeyHints(hints: [("↑↓", "move"), ("↩", "open"), ("esc", "close")])
        }
        .frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .onAppear {
            fieldFocused = true
            schedule(delay: false)
        }
        .onDisappear { searchTask?.cancel() }
        .onChange(of: query) { schedule(delay: true) }
        .onChange(of: options) { schedule(delay: false) }
        .onChange(of: files) { schedule(delay: false) }
        .onExitCommand(perform: dismiss)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in Workspace")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                TextField("Search workspace", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .accessibilityLabel("Search text")
                    .onSubmit(openSelected)
                    .onKeyPress(.downArrow) {
                        selection = min(selection + 1, max(result.matches.count - 1, 0))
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
                optionToggle("Aa", isOn: $options.caseSensitive, label: "Match Case")
                optionToggle(".*", isOn: $options.regex, label: "Use Regular Expression")
                optionToggle("ab", isOn: $options.wholeWord, label: "Match Whole Word")
            }
            Group {
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                } else if searching {
                    Text("Searching…").foregroundStyle(.secondary)
                } else if !query.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(2)
        }
        .padding(10)
    }

    private var summary: String {
        let fileCount = Set(result.matches.map(\.url)).count
        let count = result.matches.count
        return count == 0 ? "No results" : "\(count) result\(count == 1 ? "" : "s") in \(fileCount) file\(fileCount == 1 ? "" : "s")"
    }

    private func optionToggle(_ title: String, isOn: Binding<Bool>, label: String) -> some View {
        Toggle(isOn: isOn) { Text(title).font(.system(size: 11, weight: .semibold, design: .monospaced)) }
            .toggleStyle(.button)
            .controlSize(.small)
            .help(label)
            .accessibilityLabel(label)
    }

    private var results: some View {
        let selectedID = result.matches.indices.contains(selection) ? result.matches[selection].id : nil
        return ScrollViewReader { proxy in
            List {
                ForEach(groups, id: \.url) { group in
                    Section {
                        ForEach(group.matches) { match in
                            matchRow(match, selected: match.id == selectedID)
                                .id(match.id)
                                .contentShape(Rectangle())
                                .onTapGesture { open(match.url, match.line, match.column) }
                        }
                    } header: {
                        fileHeader(group.url, count: group.matches.count)
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: selection) { if let selectedID { proxy.scrollTo(selectedID) } }
        }
    }

    private var groups: [(url: URL, matches: [SearchMatch])] {
        var order: [URL] = []
        var byURL: [URL: [SearchMatch]] = [:]
        for match in result.matches {
            if byURL[match.url] == nil { order.append(match.url) }
            byURL[match.url, default: []].append(match)
        }
        return order.map { ($0, byURL[$0] ?? []) }
    }

    private func fileHeader(_ url: URL, count: Int) -> some View {
        let directory = (WorkspaceFiles.relativePath(url, root: root) as NSString).deletingLastPathComponent
        return HStack(spacing: 6) {
            FileTypeIcon(url: url)
            Text(url.lastPathComponent).fontWeight(.semibold).lineLimit(1)
            Text(directory).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(url.lastPathComponent), \(directory), \(count) match\(count == 1 ? "" : "es")")
    }

    private func matchRow(_ match: SearchMatch, selected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(match.line)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, alignment: .trailing)
            Text(highlighted(match)).font(.system(.body, design: .monospaced)).lineLimit(1)
        }
        .padding(.vertical, 1)
        .listRowBackground(selected ? Color.accentColor.opacity(0.25) : Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Line \(match.line), column \(match.column): \(match.preview)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func highlighted(_ match: SearchMatch) -> AttributedString {
        var text = AttributedString(match.preview)
        let utf16 = match.preview.utf16
        guard match.matchRange.upperBound <= utf16.count,
              let lower = utf16.index(utf16.startIndex, offsetBy: match.matchRange.lowerBound, limitedBy: utf16.endIndex),
              let upper = utf16.index(utf16.startIndex, offsetBy: match.matchRange.upperBound, limitedBy: utf16.endIndex),
              let range = Range(lower..<upper, in: text) else { return text }
        text[range].backgroundColor = Color.yellow.opacity(0.4)
        text[range].inlinePresentationIntent = .stronglyEmphasized
        return text
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            if result.truncated {
                Text("Showing the first \(result.matches.count.formatted()) matches. Refine the search to see more.")
            }
            if result.skippedFiles > 0 {
                Text("\(result.skippedFiles) binary, unreadable or non-UTF-8 file\(result.skippedFiles == 1 ? "" : "s") skipped.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, result.truncated || result.skippedFiles > 0 ? 6 : 0)
    }

    private func openSelected() {
        guard result.matches.indices.contains(selection) else { return }
        let match = result.matches[selection]
        open(match.url, match.line, match.column)
    }

    private func schedule(delay: Bool) {
        searchTask?.cancel()
        let query = query, options = options, files = files
        guard !query.isEmpty else {
            result = .empty
            searching = false
            errorText = nil
            return
        }
        searching = true
        searchTask = Task {
            do {
                if delay { try await Task.sleep(for: .milliseconds(250)) }
                let found = try await WorkspaceSearcher.search(query, in: files, options: options)
                try Task.checkCancellation()
                result = found
                errorText = nil
                selection = 0
                searching = false
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                result = .empty
                errorText = error.localizedDescription
                searching = false
            }
        }
    }
}
