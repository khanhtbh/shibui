import AppKit
import Darwin
import Observation
import SwiftUI
import SwiftTerm

enum TerminalError: LocalizedError {
    case alreadyRunning, invalidDirectory, invalidExecutable, invalidArgument, ownershipUnverified, stopTimedOut

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "A terminal session is already running."
        case .invalidDirectory: "The working directory is not an accessible local directory."
        case .invalidExecutable: "The executable is not an executable local file."
        case .invalidArgument: "Terminal arguments must not contain NUL characters."
        case .ownershipUnverified: "Process ownership could not be verified; no signal was sent."
        case .stopTimedOut: "The process has not exited. Keep the session open and stop it from the terminal."
        }

    }
}

/// Consent and close/quit prompts belong to the host. Retain this object independently of pane visibility.
@MainActor final class TerminalMenuActions: NSObject {
    let splitRight: () -> Void
    let splitLeft: () -> Void
    let splitUp: () -> Void
    let splitDown: () -> Void
    init(splitRight: @escaping () -> Void, splitLeft: @escaping () -> Void, splitUp: @escaping () -> Void, splitDown: @escaping () -> Void) {
        self.splitRight = splitRight; self.splitLeft = splitLeft; self.splitUp = splitUp; self.splitDown = splitDown
    }
    @objc func splitRightAction(_ sender: Any?) { splitRight() }
    @objc func splitLeftAction(_ sender: Any?) { splitLeft() }
    @objc func splitUpAction(_ sender: Any?) { splitUp() }
    @objc func splitDownAction(_ sender: Any?) { splitDown() }
}

final class TerminalSession: LocalProcessTerminalViewDelegate {
    private(set) var isRunning = false
    private(set) var status = "Not started"
    private(set) var error: String?
    private(set) var exitCode: Int32?
    private(set) var terminalView: NSView?
    var onExit: ((Int32?) -> Void)?
    var onFocus: (() -> Void)?
    /// Cmd-click on `path:line:column` in the output opens it in the editor instead of an external app.
    var onOpenFile: ((URL, Int, Int) -> Void)?
    /// Relative links resolve here: the start directory, then the shell's OSC 7 directory when it reports one.
    /// Splits inherit the starting directory, not the shell's later OSC 7 reports.
    var linkBase = URL(fileURLWithPath: "/")
    /// The shell's OSC 0/2 title, sanitized; nil until the shell sends one.
    var onTitle: ((String) -> Void)?
    /// A command's exit status (OSC 133;D) and run time since its OSC 133;C, when the shell has prompt integration.
    var onCommandFinished: ((Int32?, Duration?) -> Void)?
    /// The program wants you: a bell (`true`), a desktop-notification escape (OSC 9/777/99), or an
    /// OSC 7501 report moving to blocked, error or done (`false`).
    var onAttention: ((_ bell: Bool) -> Void)?
    /// Most urgent OSC 7501 state the program reports (Claude Code and other agent CLIs); nil when none.
    private(set) var programState: TerminalProgramStatusState?
    var onProgramState: (() -> Void)?
    @ObservationIgnored private var commandStart: ContinuousClock.Instant?
    /// Proves an OSC open request came from the `shibui` helper in this shell, not from printed output.
    let openToken = UUID().uuidString
    @ObservationIgnored private var oscObservation: TerminalOscObservation?

    @ObservationIgnored private var view: LocalProcessTerminalView?
    @ObservationIgnored private var policy: TerminalPolicy?
    @ObservationIgnored private var childPID: pid_t = 0
    @ObservationIgnored private var generation = UUID()

    func disconnect() {
        view?.processDelegate = nil
        view?.terminalDelegate = nil
        view?.removeFromSuperview()
        terminalView = nil
        view = nil
        policy = nil
        oscObservation = nil
        childPID = 0
        isRunning = false
        status = "Terminal closed; detached work may survive"
    }

    func start(executable: URL, arguments: [String], directory: URL) throws {
        guard !isRunning else { throw TerminalError.alreadyRunning }
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              !directory.path.contains("\0"),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              Darwin.access(directory.path, X_OK) == 0 else { throw TerminalError.invalidDirectory }
        guard executable.isFileURL, executable.path.hasPrefix("/"),
              !executable.path.contains("\0"),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw TerminalError.invalidExecutable
        }
        guard arguments.allSatisfy({ !$0.contains("\0") }) else { throw TerminalError.invalidArgument }

        let terminal = FocusReportingTerminalView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 320),
            font: .monospacedSystemFont(ofSize: 13, weight: .regular),
            options: TerminalOptions(scrollback: 1000, kittyClipboardPolicy: []))
        // LocalProcessTerminalView's OSC 52 methods are not overridable. A retained
        // forwarding delegate denies them without losing the view's PTY resize/input handling.
        terminal.didFocus = { [weak self] in self?.onFocus?() }
        let policy = TerminalPolicy(view: terminal)
        policy.session = self
        linkBase = directory
        terminal.terminalDelegate = policy
        terminal.processDelegate = self
        terminal.process.setHostLogging(directory: nil)
        oscObservation = terminal.observeOscEvents { [weak self] event in
            guard [133, ShibuiCommand.oscCode, 9, 99, 777].contains(event.code),
                  let text = String(bytes: event.payload, encoding: .utf8) else { return }
            let seen = ContinuousClock.now // when parsed, not when the main actor gets to it
            Task { @MainActor in self?.handleOsc(code: event.code, text: text, at: seen) }
        }
        self.policy = policy
        view = terminal
        terminalView = terminal
        generation = UUID()
        error = nil
        exitCode = nil
        isRunning = true
        status = "Running"

        // Pty.swift ignores chdir failure. This fixed script checks it again in
        // the child; neither paths nor arguments are interpreted as shell source.
        let script = "cd -- \"$1\" || exit 125; shift; exec \"$@\""
        var environment = ProcessInfo.processInfo.environment
        for key in ["ENV", "BASH_ENV", "SHELLOPTS", "BASHOPTS", "CDPATH", "PROMPT_COMMAND"] {
            environment.removeValue(forKey: key)
        }
        environment["TERM"] = "xterm-256color"
        // OpenTUI apps (opencode) only send notifications to terminals they recognise; Shibui reads OSC 777.
        if environment["OPENTUI_NOTIFICATION_PROTOCOL"] == nil { environment["OPENTUI_NOTIFICATION_PROTOCOL"] = "osc777" }
        environment["HISTFILE"] = "/dev/null"
        environment["SHIBUI_OPEN_TOKEN"] = openToken
        if let bin = ShibuiCommand.installDirectory() {
            environment["PATH"] = bin.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        }
        terminal.startProcess(executable: "/bin/sh",
                              args: ["-c", script, "shibui-terminal", directory.path, executable.path] + arguments,
                              environment: environment.map { "\($0.key)=\($0.value)" },
                              execName: "sh", currentDirectory: nil)
        childPID = terminal.process.shellPid
    }

    /// Signals only SwiftTerm's owned direct child. It deliberately does not kill
    /// a process group: descendants can leave that group and are not an isolation boundary.
    /// SwiftTerm serializes this signal with reaping, preventing PID-reuse signaling.
    func stop() async throws {
        guard isRunning, let terminal = view else { return }
        let token = generation
        guard childPID > 1, terminal.process.shellPid == childPID,
              getpgid(childPID) == childPID, getsid(childPID) == childPID else {
            error = TerminalError.ownershipUnverified.localizedDescription
            throw TerminalError.ownershipUnverified
        }
        status = "Stopping"
        // Interactive shells ignore SIGTERM (all terminate() sends); hang up like Terminal.app.
        // ponytail: raw kill has a tiny PID-reuse window if the child is reaped between the check and the signal.
        if terminal.process.running { kill(childPID, SIGHUP) }
        terminal.process.terminate()
        let deadline = ContinuousClock.now + .seconds(3)
        while isRunning && generation == token && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard generation == token && isRunning else { return }
        status = "Stop not confirmed"
        error = TerminalError.stopTimedOut.localizedDescription
        throw TerminalError.stopTimedOut
    }

    /// blocked > error > done > working > idle, as Herdr ranks a space by its most urgent agent.
    static func urgency(_ state: TerminalProgramStatusState) -> Int {
        switch state { case .blocked: 4; case .error: 3; case .done: 2; case .working: 1; case .idle: 0 }
    }

    fileprivate func updateProgramState(_ records: [TerminalProgramStatus]) {
        let state = records.map(\.state).max { Self.urgency($0) < Self.urgency($1) }
        guard state != programState else { return }
        programState = state
        onProgramState?()
        if let state, state == .blocked || state == .error || state == .done { onAttention?(false) }
    }

    @MainActor fileprivate func handleOsc(code: Int, text: String, at seen: ContinuousClock.Instant) {
        // iTerm2 (OSC 9, but not ConEmu's 9;4 progress), rxvt/Ghostty (777;notify) and kitty (99) notifications.
        if code == 9 || code == 99 || code == 777 {
            if (code == 9 && !text.hasPrefix("4;")) || (code == 777 && text.hasPrefix("notify;")) || code == 99 { onAttention?(false) }
            return
        }
        if code == 133 {
            // "C" = command started, "D" or "D;<exit>" = finished; other 133 actions are prompt marks.
            if text == "C" || text.hasPrefix("C;") { commandStart = seen; return }
            guard text == "D" || text.hasPrefix("D;") else { return }
            let took = commandStart.map { seen - $0 }
            commandStart = nil
            onCommandFinished?(text.split(separator: ";").dropFirst().first.flatMap { Int32($0) }, took)
        } else if let path = ShibuiCommand.path(from: text, token: openToken),
                  let hit = TerminalLink.file(path, base: linkBase) {
            onOpenFile?(hit.url, hit.line, hit.column)
        }
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === view else { return }
        finish(exitCode: exitCode, failure: nil)
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard source === view else { return }
        finish(exitCode: nil, failure: "The terminal process could not be started.")
    }

    private func finish(exitCode: Int32?, failure: String?) {
        view?.processDelegate = nil
        view?.terminalDelegate = nil
        view?.removeFromSuperview()
        terminalView = nil
        view = nil
        policy = nil
        oscObservation = nil
        childPID = 0
        isRunning = false
        self.exitCode = exitCode
        error = failure
        status = failure ?? exitCode.map { "Exited (\($0))" } ?? "Exited"
        onExit?(exitCode)
    }
}

@MainActor
private final class TerminalPolicy: TerminalViewDelegate {
    private weak var view: LocalProcessTerminalView?
    weak var session: TerminalSession?
    init(view: LocalProcessTerminalView) { self.view = view }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view?.send(source: source, data: data) }
    func setTerminalTitle(source: TerminalView, title: String) {
        let clean = String(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(120))
            .trimmingCharacters(in: .whitespaces)
        if !clean.isEmpty { session?.onTitle?(clean) }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, let url = directory.hasPrefix("/") ? URL(fileURLWithPath: directory) : URL(string: directory),
              url.isFileURL else { return }
        session?.linkBase = URL(fileURLWithPath: url.path)
    }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if let session, let open = session.onOpenFile, let hit = TerminalLink.file(request.link, base: session.linkBase) {
            open(hit.url, hit.line, hit.column)
        } else {
            request.openDefault() // URLs and folders: SwiftTerm's checked opener (blocks unsafe files, confirms odd schemes).
        }
    }
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) { session?.onAttention?(true) }
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) { session?.updateProgramState(records) }
}

/// SwiftTerm updates `hasFocus` from its native first-responder methods. Observe it
/// rather than adding a gesture recognizer that can steal text selection or mouse reporting.
@MainActor private final class FocusReportingTerminalView: LocalProcessTerminalView {
    var didFocus: (() -> Void)?
    var contextMenuItems: (() -> [NSMenuItem])?
    /// The installed theme variant (compared by content), so SwiftUI updates do not reinstall it.
    var installedTheme: EditorTheme.Variant?
    /// A divider drag resizes like a window live-resize: SwiftTerm then queues one reflow per frame.
    override var inLiveResize: Bool { super.inLiveResize || ResizeCursorRegion.CursorView.isDragging }
    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            if newValue { didFocus?() }
        }
    }

    // Dropping files (Finder, the navigator) types their shell-quoted paths, like Terminal.app.
    // pasteText goes through SwiftTerm's paste path, so bracketed paste and sanitizing apply.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
    }

    // Right-click context menu. SwiftTerm has none of its own, so AppKit falls through
    // here with an empty menu; give one: Copy (when selected), Paste, Select All.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard currentMouseMode == .off else { return nil }
        let menu = NSMenu()
        if let contextMenuItems {
            contextMenuItems().forEach(menu.addItem)
            if !menu.items.isEmpty { menu.addItem(.separator()) }
        }
        let copy = NSMenuItem(title: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        copy.target = self
        copy.isEnabled = selectionActive
        menu.addItem(copy)
        let paste = NSMenuItem(title: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        paste.target = self
        menu.addItem(paste)
        let selectAll = NSMenuItem(title: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        selectAll.target = self
        menu.addItem(selectAll)
        return menu
    }

    private static func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { Self.urls(sender).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.urls(sender)
        guard !urls.isEmpty else { return false }
        pasteText(TerminalDrop.text(for: urls))
        window?.makeFirstResponder(self)
        return true
    }
}

enum TerminalLink {
    /// `path`, `path:line` or `path:line:column` (relative, `~/`, absolute or `file://`) naming an existing regular file.
    // ponytail: bare names without a slash ("main.swift:3") are not detected by SwiftTerm; add a custom matcher if agents print them.
    static func file(_ link: String, base: URL) -> (url: URL, line: Int, column: Int)? {
        var path = link.hasPrefix("file:") ? URL(string: link)?.path ?? "" : link
        var numbers: [Int] = []
        if let range = path.range(of: #"(:[0-9]+){1,2}$"#, options: .regularExpression) {
            numbers = path[range].split(separator: ":").compactMap { Int($0) }
            path.removeSubrange(range)
        }
        path = NSString(string: path).expandingTildeInPath
        guard !path.isEmpty else { return nil }
        let url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return (url, max(1, numbers.first ?? 1), max(1, numbers.dropFirst().first ?? 1))
    }
}

/// `shibui <file>[:line[:col]]` in the built-in terminal opens the file in this window. The helper
/// prints a private OSC carrying the shell's token, so `cat`-ed output cannot forge a request.
enum ShibuiCommand {
    static let oscCode = 7717
    static let script = """
    #!/bin/sh
    # Installed by Shibui. Opens files in the Shibui window that owns this terminal.
    [ -n "$SHIBUI_OPEN_TOKEN" ] || { echo "shibui: run this inside a Shibui terminal" >&2; exit 1; }
    [ $# -gt 0 ] || { echo "usage: shibui <file>[:line[:column]]..." >&2; exit 2; }
    for f in "$@"; do
      case "$f" in /*) p="$f" ;; *) p="$PWD/$f" ;; esac
      printf '\\033]7717;%s;%s\\007' "$SHIBUI_OPEN_TOKEN" "$p" > /dev/tty
    done
    """

    /// `token;path` → path, only when the token matches and the path is an absolute, control-free string.
    static func path(from payload: String, token: String) -> String? {
        guard let split = payload.firstIndex(of: ";"), payload[..<split] == token else { return nil }
        let path = String(payload[payload.index(after: split)...])
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return path
    }

    /// Writes the helper to Application Support/Shibui/bin (once per launch) and returns that folder.
    @MainActor static func installDirectory() -> URL? {
        if let installed { return installed }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let bin = support.appendingPathComponent("Shibui/bin", isDirectory: true)
        let file = bin.appendingPathComponent("shibui")
        do {
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data(script.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        } catch { return nil }
        installed = bin
        return bin
    }
    @MainActor private static var installed: URL?
}

enum TerminalDrop {
    /// Space-separated paths, each single-quoted unless it is plainly safe, plus a trailing space.
    static func text(for urls: [URL]) -> String {
        urls.map { url in
            let path = url.path
            let safe = !path.isEmpty && path.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) && $0.isASCII || "/._-+,:@%".unicodeScalars.contains($0)
            }
            return safe ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ") + " "
    }
}

struct TerminalPane: NSViewRepresentable {
    // Inset the actual PTY view, not an overlay, so SwiftTerm computes columns/rows
    // and mouse-reporting coordinates from exactly the drawable area.
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 8
    let session: TerminalSession
    var contextMenuItems: (() -> [NSMenuItem])? = nil
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("editor.font") private var font = "System Monospaced"
    @AppStorage("editor.size") private var size = 14.0
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSView { HostContainer() }

    func updateNSView(_ container: NSView, context: Context) {
        let terminal = session.terminalView
        if let view = terminal as? FocusReportingTerminalView {
            view.contextMenuItems = contextMenuItems
            let dark = colorScheme == .dark
            let editorTheme = ThemeStore.shared.theme(named: theme)
            let palette = editorTheme.palette(dark: dark)
            let foreground = ThemePalette.color(palette.text)
            let background = ThemePalette.color(palette.editor)
            if view.nativeForegroundColor != foreground { view.nativeForegroundColor = foreground }
            if view.nativeBackgroundColor != background { view.nativeBackgroundColor = background }
            let key = dark ? editorTheme.dark : editorTheme.light
            if view.installedTheme != key {
                view.installedTheme = key
                view.installColors(editorTheme.ansi(dark: dark).map {
                    let c = ThemePalette.color($0)
                    return SwiftTerm.Color(red8: UInt16(c.redComponent * 255), green8: UInt16(c.greenComponent * 255), blue8: UInt16(c.blueComponent * 255))
                })
                let accent = ThemePalette.color(palette.accent)
                view.caretColor = accent
                view.selectedTextBackgroundColor = accent.blended(withFraction: dark ? 0.6 : 0.75, of: background) ?? accent
                view.selectedTextForegroundColor = foreground
                // CLIs pick colors for an unknown background; lift any that fall below WCAG AA (VS Code's default).
                view.minimumContrastRatio = 4.5
            }
            let pointSize = min(32, max(10, size))
            let resolvedFont = (font == "System Monospaced" ? nil : NSFont(name: font, size: pointSize)) ?? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
            if view.font != resolvedFont { view.font = resolvedFont }
        }
        for child in container.subviews where child !== terminal { child.removeFromSuperview() }
        guard let terminal else { return }
        (container as? HostContainer)?.terminal = terminal
        // While SwiftUI swaps containers (a split pane closing), the replacement is not yet in a
        // window and the old one still is. Only a container that is in a window, or a terminal
        // that has no window yet, may take the view; otherwise the live terminal is pulled out
        // of the window and stays blank until the next update.
        guard container.window != nil || terminal.window == nil else { return }
        HostContainer.adopt(terminal, into: container)
    }

    /// Hosts the session's terminal view and re-adopts it as soon as it reaches a window, so a
    /// container created mid-update does not depend on a later SwiftUI update to show the terminal.
    final class HostContainer: NSView {
        weak var terminal: NSView?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let terminal, terminal.superview !== self else { return }
            HostContainer.adopt(terminal, into: self)
        }
        static func adopt(_ terminal: NSView, into container: NSView) {
            guard terminal.superview !== container else { return }
            terminal.removeFromSuperview()
            terminal.frame = container.bounds
            terminal.autoresizingMask = [.width, .height]
            container.addSubview(terminal)
            // SwiftTerm draws from its own frame driver, not AppKit, so needsDisplay is ignored:
            // ask for a frame explicitly, now and once layout has settled.
            if let view = terminal as? LocalProcessTerminalView {
                view.requestRedraw()
                DispatchQueue.main.async { [weak view] in view?.requestRedraw() }
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        // Closing a split makes SwiftUI build a new container for the surviving pane and tear
        // the old one down afterwards. The new container may already have adopted the PTY
        // view by then, so only detach the views this container still owns. (Removing
        // unconditionally pulled the live terminal out of the window until the next update.)
        nsView.subviews.forEach { if $0.superview === nsView { $0.removeFromSuperview() } }
    }
}
