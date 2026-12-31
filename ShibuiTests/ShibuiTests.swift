import Foundation
import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Shibui

@Test @MainActor func dividerOwnsHoverAndTracksHorizontalDrag() throws {
    let divider = ResizeCursorRegion.CursorView(frame: NSRect(x: 0, y: 0, width: 8, height: 100))
    #expect(divider.hitTest(NSPoint(x: 4, y: 50)) === divider)
    divider.updateTrackingAreas()
    #expect(divider.trackingAreas.contains { $0.options.contains(.cursorUpdate) })
    var adjustment: CGFloat = 0
    divider.adjust = { adjustment += $0 }
    func mouse(_ kind: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 50), modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    divider.mouseDown(with: try mouse(.leftMouseDown, 4))
    divider.mouseDragged(with: try mouse(.leftMouseDragged, 14))
    divider.mouseDragged(with: try mouse(.leftMouseDragged, 12))
    divider.mouseUp(with: try mouse(.leftMouseUp, 12))
    #expect(adjustment == 8)
}

@Test @MainActor func navigatorCreatesTransfersAndPreviewsFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = try NavigatorFiles.create(named: "docs", in: root, folder: true)
    let file = try NavigatorFiles.create(named: "readme.md", in: root, folder: false)
    #expect(throws: ShibuiError.self) { try NavigatorFiles.create(named: "../outside", in: root, folder: false) }
    #expect(throws: ShibuiError.self) { try NavigatorFiles.transfer(folder, into: folder, move: true) }
    let copy = try NavigatorFiles.transfer(file, into: folder, move: false)
    #expect(throws: ShibuiError.self) { try NavigatorFiles.transfer(file, into: folder, move: true) }
    #expect(FileManager.default.fileExists(atPath: file.path))
    let other = try NavigatorFiles.create(named: "other", in: root, folder: true)
    let moved = try NavigatorFiles.transfer(copy, into: other, move: true)
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    let workspace = Workspace()
    workspace.showPreview(for: moved)
    #expect(workspace.visible && workspace.fileURL == moved.resolvingSymlinksInPath().standardizedFileURL)
    #expect(!Workspace.supportsPreview(root.appendingPathComponent("main.swift")))
}

@Test @MainActor func editorFirstStartupAndSearchNavigation() throws {
    let workspace = Workspace()
    #expect(workspace.documents.isEmpty)
    #expect(!workspace.visible)
    #expect(workspace.terminals.tabs.isEmpty)
    #expect(PluginRegistry.builtin.preview(.swift) == nil)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift")
    try Data("one\ntwo\nthree".utf8).write(to: url)
    defer { do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup: \(error)") } }
    workspace.open(url, line: 2, column: 3)
    #expect(workspace.reveal?.line == 2)
    #expect(workspace.reveal?.column == 3)
    let document = try #require(workspace.currentDocument)
    workspace.newDocument()
    #expect(workspace.reveal == nil)
    workspace.select(document)
    workspace.goToLine("3:2")
    #expect(workspace.reveal?.line == 3)
    #expect(workspace.reveal?.column == 2)
    workspace.goToLine("0")
    #expect(workspace.error != nil)
}

@Test(arguments: [false, true])
@MainActor func agentWorkspaceLayoutIsUsableWithoutExecution(dark: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { do { if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) } } catch { Issue.record("Cleanup: \(error)") } }
    let model = TerminalWorkspaceModel()
    let workspace = Workspace()
    workspace.newDocument()
    workspace.folderURL = directory
    workspace.projectName = "Shibui"
    let host = NSHostingView(rootView: TerminalWorkspacePane(model: model, workspace: workspace)
        .environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    for width in [640, 960] {
        window.setContentSize(NSSize(width: width, height: 720))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 720)
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        #expect(model.tabs.isEmpty)
        #expect(!model.hasRunningSessions)
        if let capture = ProcessInfo.processInfo.environment["SWIFTER_AGENT_UI_CAPTURE"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: capture).appendingPathComponent("agent-\(dark ? "dark" : "light")-\(width).png"))
        }
    }
}

@Test @MainActor func externalEditsReloadCleanBuffersButPreserveDirtyBuffers() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let document = try #require(workspace.currentDocument)
    let url = URL(fileURLWithPath: "/tmp/shibui-reconciliation-fixture.swift")
    document.fileURL = url
    document.text = "original"
    document.baseline = Data("original".utf8)
    workspace.reconcileExternalChange(url, result: .success(Data("external".utf8)))
    #expect(document.text == "external")
    #expect(document.reloadVersion == 1)
    #expect(!document.dirty)
    workspace.edited("my edits")
    workspace.reconcileExternalChange(url, result: .success(Data("agent edits".utf8)))
    #expect(document.text == "my edits")
    #expect(document.baseline == Data("external".utf8))
    #expect(document.externalChange == Data("agent edits".utf8))
    workspace.reconcileExternalChange(url, result: .failure(ShibuiError.message("File was deleted")))
    #expect(document.text == "my edits")
    #expect(document.externalError == "File was deleted")
}

@Test func codeOutlineTracksNestedScopesAndIgnoresLiteralBraces() throws {
    let source = "struct Demo {\r\n    let emoji = \"🧭 {\"\r\n    // }\r\n    func run() {\r\n        print(emoji)\r\n    }\r\n}\r\n"
    let tokens = try SyntaxHighlighter.tokens(in: source, language: .swift)
    let outline = CodeOutline(source: source, tokens: tokens)
    #expect(outline.lines.count == 8)
    #expect(outline.pinnedLines(before: 4) == [0, 3])
    #expect(outline.pinnedLines(before: 6).isEmpty)
    #expect(outline.line(at: (source as NSString).range(of: "print").location) == 4)
    #expect(outline.starts.last == (source as NSString).length)
    #expect(CodeOutline(source: "", tokens: []).starts == [0])
}

@Test @MainActor func languageLogosDecodeAndMapExtensions() throws {
    #expect(LanguageLogo.detect("TSX") == .typescript)
    #expect(LanguageLogo.detect("kt") == .kotlin)
    for logo in LanguageLogo.allCases {
        let image = try #require(LanguageLogo.images[logo])
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
    }
    }

    @Test @MainActor func editorNavigationFollowsScrollAndEdits() async throws {
        let defaultsName = "ShibuiTests.Navigation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(14.0, forKey: "editor.size")
        let source = "struct Example {\n    func render() {\n" + (0..<120).map { "        let value\($0) = \"Line \($0)\"\n" }.joined() + "    }\n}\n"
        let host = NSHostingView(rootView: SwiftEditor(documentID: UUID(), initialText: source, changed: { _ in })
            .defaultAppStorage(defaults).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(NSSize(width: 800, height: 500))
        window.orderFront(nil)
        defer { window.close() }
        func find(_ view: NSView) -> CodeScrollView? {
            if let scroll = view as? CodeScrollView { return scroll }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(find(host))
        let text = try #require(scroll.documentView as? NSTextView)
        let map = try #require(scroll.subviews.compactMap { $0 as? CodeMapView }.first)
        let header = try #require(scroll.subviews.compactMap { $0 as? ScopeHeaderView }.first)
        #expect(map.frame.width == 76)
        #expect(map.frame.minX >= scroll.contentView.frame.maxX)
        scroll.reveal(line: 65)
        try await Task.sleep(for: .milliseconds(100))
        #expect(scroll.visibleLines().contains(65))
        #expect(header.lines == [0, 1])
        #expect(!header.isHidden && header.frame.height > 0)
        #expect(header.frame.minY == scroll.contentView.frame.minY)
        let point = map.convert(NSPoint(x: 20, y: 280), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        map.mouseDown(with: event)
        #expect(scroll.visibleLines().lowerBound > 65)
        if let directory = ProcessInfo.processInfo.environment["SWIFTER_TABS_CAPTURE"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("editor-navigation.png"))
        }
        text.selectAll(nil)
        text.insertText("let value = 1\n", replacementRange: text.selectedRange())
        try await Task.sleep(for: .milliseconds(200))
        #expect(scroll.outline.lines == ["let value = 1", ""])
        #expect(header.lines.isEmpty)
        #expect(scroll.mapStrokes.count == 2)
    }

@Test @MainActor func bundledLucideIconsRenderAsNativeImages() throws {
    for symbol in LucideSymbol.allCases {
        let url = try #require(Bundle.main.url(forResource: symbol.rawValue, withExtension: "svg", subdirectory: "Icons"))
        let image = try #require(NSImage(contentsOf: url))
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let visible = (0..<bitmap.pixelsWide).contains { x in
            (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
        }
        #expect(visible, "Bundled icon must draw visible strokes: \(symbol.rawValue)")
    }
}

@Test(arguments: [false, true])
@MainActor func tabPaddingSelectsDocumentAndCloseRemainsIndependent(dark: Bool) async throws {
    let workspace = Workspace()
    workspace.newDocument()
    workspace.automatic = false
    workspace.currentDocument?.fileURL = URL(fileURLWithPath: "/tmp/first.swift")
    let first = try #require(workspace.currentDocument)
    let second = EditorDocument(text: "// Second file", fileURL: URL(fileURLWithPath: "/tmp/second.swift"))
    workspace.documents.append(second)
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace).environment(\.colorScheme, dark ? .dark : .light))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 800), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    // Keep hit-test coordinates independent of the host's intrinsic sizing.
    host.sizingOptions = []
    window.contentView = host
    window.setContentSize(NSSize(width: 1250, height: 800))
    host.frame = NSRect(x: 0, y: 0, width: 1250, height: 800)
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    func click(x: CGFloat, top: CGFloat) throws {
        let point = host.convert(NSPoint(x: x, y: host.isFlipped ? top : host.bounds.height - top), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }
    // Browser-style tabs start past the traffic lights (80) and are 200 wide.
    // Click the blank leading padding of each tab.
    // Poll rather than sleep a fixed time: parallel tests can delay layout and event delivery,
    // so a selection click is resent until it lands (selecting is idempotent).
    func settle(_ done: () -> Bool) async throws { for _ in 0..<40 where !done() { try await Task.sleep(for: .milliseconds(50)) } }
    func select(x: CGFloat, _ done: () -> Bool) async throws {
        for _ in 0..<10 where !done() { try click(x: x, top: 22); try await settle(done) }
    }
    try await select(x: 300) { workspace.documentID == second.id }
    #expect(workspace.documentID == second.id)
    try await select(x: 100) { workspace.documentID == first.id }
    #expect(workspace.documentID == first.id)
    if let directory = ProcessInfo.processInfo.environment["SWIFTER_TABS_CAPTURE"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(dark ? "tabs-dark.png" : "tabs-light.png"))
    }
    // Spare tab-bar space must not act as a stretched tab or close control.
    try click(x: 900, top: 22)
    #expect(workspace.documents.count == 2)
    #expect(workspace.documentID == first.id)
    // Second tab spans 280–480; its close button is the trailing 26 points before 4 points of padding.
    try click(x: 463, top: 22)
    try await settle { workspace.documents.count == 1 }
    #expect(workspace.documents.count == 1)
    #expect(workspace.documentID == first.id)
}

@Test @MainActor func htmlScriptsRequireConsentAndCannotFetchNetwork() async throws {
    for allowed in [false, true] {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: "window.addEventListener('message', e => { document.title = e.data; });", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let delegate = HTMLDocumentPreview.Coordinator()
        web.navigationDelegate = delegate
        let source = "<h1>Hello HTML</h1><script>fetch('https://example.com/forbidden').then(() => parent.postMessage('network-allowed','*')).catch(() => parent.postMessage('script-ran-network-blocked','*'));</script>"
        web.loadHTMLString(HTMLDocumentPreview.page(source: source, scriptsAllowed: allowed), baseURL: nil)
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(100))
            if !web.isLoading, (!allowed || web.title == "script-ran-network-blocked") { break }
        }
        if allowed { #expect(web.title == "script-ran-network-blocked") }
        else { #expect(web.title != "script-ran-network-blocked" && web.title != "network-allowed") }
        web.stopLoading(); web.navigationDelegate = nil
    }
}

@Test func largeTextAndMarkdownHaveNoByteCutoff() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
    let text = String(repeating: "a", count: 4 * 1024 * 1024 + 1)
    try Data(text.utf8).write(to: root)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup: \(error)") } }
    #expect(try SourceFile.read(root).0.count == text.count)
    let request = PreviewRequest(source: text)
    guard case .markdown(let output) = try await MarkdownPreviewPlugin().render(request) else { Issue.record("Wrong output"); return }
    #expect(output.count == text.count)
}

@Test @MainActor func rasterImageOpensWithoutTextDecoding() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    defer { do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup: \(error)") } }
    let workspace = Workspace()
    workspace.newDocument()
    workspace.load(url)
    #expect(workspace.currentDocument?.picture != nil)
    #expect(workspace.currentDocument?.text.isEmpty == true)
    #expect(!workspace.dirty)
    #expect(workspace.documentPreview)
}

@Test func pluginRegistrationSupportsNewLanguagesAndRejectsConflicts() throws {
    struct Example: LanguagePlugin {
        let id = SourceLanguage(rawValue: "example")
        let extensions: Set<String> = ["example"]
        let lineComment: String? = ";"
        func tokens(in source: String) throws -> [SyntaxToken] { [] }
    }
    let registry = try PluginRegistry(languages: [Example()], previews: [])
    #expect(registry.detect(URL(fileURLWithPath: "a.EXAMPLE")) == SourceLanguage(rawValue: "example"))
    #expect(registry.language(SourceLanguage(rawValue: "example"))?.lineComment == ";")
    #expect(throws: ShibuiError.self) { try PluginRegistry(languages: [Example(), Example()], previews: []) }
    #expect(PluginRegistry.builtin.preview(.swift) == nil)
    #expect(PluginRegistry.builtin.preview(.markdown) != nil)
    #expect(PluginRegistry.builtin.preview(.kotlin) == nil)
}

@Test @MainActor func markdownRendersOfflineMermaidAndRejectsExecutableMarkup() async throws {
    let source = "# Hello\n\n**bold**\n\n```mermaid\nflowchart LR\n A[Start] --> B[Done]\n```\n<script>window.documentInjected=true</script>\n<img src='https://example.com/private' onerror='window.documentInjected=true'>"
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 600), configuration: configuration)
    var initialRenderFinished = false
    let coordinator = MarkdownPreview.Coordinator(completed: { error in
        #expect(error == nil)
        initialRenderFinished = true
    })
    coordinator.source = source
    coordinator.rendererView = web
    let url = try #require(Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Markdown"))
    coordinator.documentURL = url
    web.navigationDelegate = coordinator
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    defer { web.stopLoading(); coordinator.watchdog?.cancel(); web.navigationDelegate = nil }
    for _ in 0..<100 {
        if initialRenderFinished { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(initialRenderFinished)
    _ = try await web.callAsyncJavaScript("return await window.renderDocument(source)", arguments: ["source": source], in: nil, contentWorld: .page)
    let check = try await web.evaluateJavaScript("document.querySelector('h1').textContent === 'Hello' && document.querySelectorAll('.diagram svg').length === 1 && document.querySelector('.diagram').textContent.includes('Start') && document.querySelectorAll('#content script, #content img').length === 0 && window.documentInjected !== true")
    #expect(check as? Bool == true)
    let diagram = try await web.callAsyncJavaScript("await window.renderDocument(src, {}, true); return !!document.querySelector('.diagram svg.pele-flowchart');", arguments: ["src": "flowchart LR\n A --> B"], in: nil, contentWorld: .page)
    #expect(diagram as? Bool == true)
    // Two Snappy-compressed strings written by Apache Arrow, no runtime dependency on Arrow.
    let parquet = "UEFSMRUEFSIVJkwVBBUAEgAAEUAEAAAAT3NsbwUAAABLeW90bxUAFRIVFiwVBBUQFQYVBhwAAAAJIAIAAAAEAQEDAhUEGSw1ABgGc2NoZW1hFQIAFQwlAhgEY2l0eSUATBwAAAAWBBkcGRwmABwVDBk1AAYQGRgEY2l0eRUCFgQWdhZ+JkomCCksFQQVABUCABUAFRAVAgA8FhIZBhkmAAQAAAAWdhYEJggWfgAoIHBhcnF1ZXQtY3BwLWFycm93IHZlcnNpb24gMjYuMC4xGRwcAAAAkgAAAFBBUjE="
    let cells = try await web.callAsyncJavaScript("await window.renderParquet(bytes, {}); return Array.from(document.querySelectorAll('th,td'), e => e.textContent);", arguments: ["bytes": parquet], in: nil, contentWorld: .page)
    #expect(cells as? [String] == ["city", "Oslo", "Kyoto"])
    // A diagram that cannot be parsed is reported in place; the rest of the document still renders.
    let invalid = try await web.callAsyncJavaScript("const r = await window.renderDocument(source); return r.failed === 1 && document.querySelectorAll('.diagram-error[role=alert]').length === 1 && document.querySelector('h1').textContent === 'Kept';", arguments: ["source": "# Kept\n```mermaid\nnot a diagram\n```"], in: nil, contentWorld: .page)
    #expect(invalid as? Bool == true)
    _ = try await web.callAsyncJavaScript("return await window.renderDocument(source)", arguments: ["source": "# Recovered"], in: nil, contentWorld: .page)
    #expect(try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String == "Recovered")
    let blocked = try await web.callAsyncJavaScript("try { await fetch('https://example.com/blocked'); return false; } catch(e) { return true; }", arguments: [:], in: nil, contentWorld: .page)
    #expect(blocked as? Bool == true)
    let themeStyle = ThemeStore.shared.theme(named: "Ocean").palette(dark: true).web(font: "Menlo", size: 20, dark: true)
    _ = try await web.callAsyncJavaScript("return await window.renderDocument(source, style)", arguments: ["source": "# Themed\n```mermaid\nflowchart LR\n A[Start] --> B[Done]\n```", "style": themeStyle], in: nil, contentWorld: .page)
    let themed = try await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor === 'rgb(21, 38, 49)' && getComputedStyle(document.documentElement).fontSize === '20px' && getComputedStyle(document.documentElement).fontFamily.includes('Menlo') && getComputedStyle(document.querySelector('.diagram .pele-node rect')).rx === '8px'")
    #expect(themed as? Bool == true)
}

@Test @MainActor func markdownAutomaticallyRendersWithoutExecutionConsent() async throws {
    let workspace = Workspace()
    workspace.newDocument()
    workspace.visible = true
    let document = EditorDocument(text: "# Unsaved preview", fileURL: URL(fileURLWithPath: "/tmp/test.md"))
    document.dirty = true
    workspace.documents.append(document)
    workspace.select(document)
    for _ in 0..<50 {
        if workspace.markdownSource != nil || !workspace.diagnostics.isEmpty { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(workspace.markdownSource == document.text)
    #expect(workspace.diagnostics.isEmpty)
    #expect(workspace.automatic)
    await workspace.shutdown()
    #expect(workspace.markdownSource == nil)
}

@Test func rustLifetimesDoNotConsumeFollowingCode() throws {
    let source = "fn borrow<'a>(x: &'a str) -> &'static str {\n let c = 'x';\n return \"ok\";\n}"
    let tokens = try SyntaxHighlighter.tokens(in: source, language: .rust)
    let words = tokens.filter { $0.kind == .keyword }.map { (source as NSString).substring(with: $0.range) }
    #expect(words.contains("let"))
    #expect(words.contains("return"))
    #expect(tokens.contains { $0.kind == .string && (source as NSString).substring(with: $0.range) == "'x'" })
}

@Test func specialManifestAndTextFilesAreRejected() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup failed: \(error)") } }
    let pipe = root.appendingPathComponent("pom.xml")
    #expect(mkfifo(pipe.path, 0o600) == 0)
    #expect(try FolderReader.read(root).map(\.name) == ["pom.xml"])
    #expect(throws: ShibuiError.self) { try SourceFile.read(pipe) }
}

@Test @MainActor func settingsUpdateExistingEditorWithoutChangingText() async throws {
    let name = "ShibuiTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("Ocean", forKey: "editor.theme")
    defaults.set(18.0, forKey: "editor.size")
    let host = NSHostingView(rootView: SwiftEditor(documentID: UUID(), initialText: "let value = 42", changed: { _ in }).defaultAppStorage(defaults))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func find(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap { find($0) }.first
    }
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    let editor = try #require(find(host))
    #expect(editor.font?.pointSize == 18)
    // Code always sits on an opaque card, whatever the window translucency.
    #expect(editor.backgroundColor == ThemePalette.color(ThemeStore.shared.theme(named: "Ocean").palette(dark: host.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua).editor))
    #expect(editor.backgroundColor.alphaComponent == 1)
    #expect(editor.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ThemeStore.shared.theme(named: "Ocean").color(for: .keyword))
    defaults.set("Forest", forKey: "editor.theme")
    defaults.set(20.0, forKey: "editor.size")
    try await Task.sleep(for: .milliseconds(250))
    #expect(editor.font?.pointSize == 20)
    #expect(editor.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ThemeStore.shared.theme(named: "Forest").color(for: .keyword))
    #expect(editor.string == "let value = 42")
    let scroll = try #require(editor.enclosingScrollView as? CodeScrollView)
    #expect(scroll.hasVerticalRuler && scroll.rulersVisible)
    #expect(scroll.outline.lines == ["let value = 42"])
    #expect(!scroll.mapStrokes[0].isEmpty)
}

@Test @MainActor func languageProfilesAndSafeStrings() throws {
    let samples: [(String, String, String)] = [
        ("swift", "let s = \"// not a comment\"", "let"), ("kt", "val s = \"hello\"", "val"),
        ("dart", "final s = 'hello'", "final"), ("java", "public class Demo {}", "public"),
        ("js", "const s = 'hello'", "const"), ("ts", "interface Demo {}", "interface"),
        ("py", "def demo(): # note", "def"), ("c", "int value = 42;", "int"),
        ("cpp", "namespace Demo {}", "namespace"), ("cs", "using System;", "using"),
        ("rs", "fn main() {}", "fn"), ("sql", "select value from demo", "select"),
        ("sh", "export VALUE=1", "export"), ("ps1", "function Demo {}", "function")
    ]
    for (ext, source, keyword) in samples {
        let language = SourceLanguage.detect(URL(fileURLWithPath: "test." + ext))
        let tokens = try SyntaxHighlighter.tokens(in: source, language: language)
        #expect(tokens.contains { $0.kind == .keyword && (source as NSString).substring(with: $0.range) == keyword })
    }
    for language in SourceLanguage.allCases {
        _ = try SyntaxHighlighter.tokens(in: "let s = \"hello\" // note\n# Heading", language: language)
    }
    #expect(SourceLanguage.detect(URL(fileURLWithPath: "data.bin")) == .plain)
    #expect(ThemeStore.shared.theme(named: "Ocean").color(for: .keyword) != ThemeStore.shared.theme(named: "Dusk").color(for: .keyword))
}

@Test func lineEditsPreserveNewlinesAndRoundTripComments() {
    let source = "  first\n  second\n"
    let commented = SwiftEditor.LineEditing.transform(source, action: .comment, width: 4, comment: "//")
    #expect(commented == "  // first\n  // second\n")
    #expect(SwiftEditor.LineEditing.transform(commented, action: .comment, width: 4, comment: "//") == source)
    let indented = SwiftEditor.LineEditing.transform(source, action: .indent, width: 4, comment: nil)
    #expect(SwiftEditor.LineEditing.transform(indented, action: .outdent, width: 4, comment: nil) == source)
}

@Test func foldersExcludeBuildTreesAndSymbolicLinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup failed: \(error)") } }
    try Data("fn main() {}".utf8).write(to: root.appendingPathComponent("main.rs"))
    try Data("[package]".utf8).write(to: root.appendingPathComponent("Cargo.toml"))
    try FileManager.default.createDirectory(at: root.appendingPathComponent("target"), withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
    let hiddenFolder = root.appendingPathComponent(".config")
    try FileManager.default.createDirectory(at: hiddenFolder, withIntermediateDirectories: false)
    try Data().write(to: hiddenFolder.appendingPathComponent(".settings"))
    try Data().write(to: root.appendingPathComponent(".gitignore"))
    let nodes = try FolderReader.read(root)
    #expect(Set(nodes.map(\.name)) == ["main.rs", "Cargo.toml", ".config", ".gitignore"])
    #expect(nodes.first { $0.name == ".config" }?.children?.map(\.name) == [".settings"])
    try Data("org.springframework.boot".utf8).write(to: root.appendingPathComponent("build.gradle.kts"))
    #expect(try FolderReader.read(root).contains { $0.name == "build.gradle.kts" })
}

@Test func largeFoldersOpenWithoutAnEntryLimit() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-large-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for folder in 0..<11 {
        let directory = root.appendingPathComponent("f\(folder)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in 0..<500 { FileManager.default.createFile(atPath: directory.appendingPathComponent("\(file).txt").path, contents: nil) }
    }
    let nodes = try FolderReader.read(root)
    #expect(nodes.reduce(0) { $0 + 1 + ($1.children?.count ?? 0) } == 5_511)
}

@Test @MainActor func changesTabCoversTheCardAndRestoresTheDocument() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let doc = try #require(workspace.currentDocument)
    workspace.openChanges()
    #expect(workspace.selectedTabID == workspace.changesID && workspace.cardCovered && !workspace.previewShowing)
    #expect(workspace.tabs.map(\.id) == [doc.id, workspace.changesID])
    workspace.openChanges() // a second open reuses the one tab
    #expect(workspace.tabs.count == 2)
    workspace.select(.document(doc))
    #expect(workspace.selectedTabID == doc.id && !workspace.cardCovered)
    workspace.select(.changes(workspace.changesID))
    workspace.close(.changes(workspace.changesID))
    #expect(workspace.tabs.map(\.id) == [doc.id] && workspace.selectedTabID == doc.id && !workspace.cardCovered)
}

@Test @MainActor func editorWrapsWithoutHorizontalScrollingDuringResize() async throws {
    let source = String(repeating: "let value = 123; ", count: 80)
    let host = NSHostingView(rootView: SwiftEditor(documentID: UUID(), initialText: source, changed: { _ in }))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func editor(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    var retainedEditor: NSTextView?
    var wideHeight: CGFloat = 0
    for width in [700.0, 350.0, 700.0] {
        window.setContentSize(NSSize(width: width, height: 400))
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let text = try #require(editor(in: host))
        let scroll = try #require(text.enclosingScrollView)
        let container = try #require(text.textContainer)
        let layout = try #require(text.layoutManager)
        layout.ensureLayout(for: container)
        #expect(!scroll.hasHorizontalScroller)
        #expect(text.frame.width <= scroll.contentSize.width + 1)
        if scroll.bounds.width >= 420 { #expect(scroll.contentView.frame.maxX <= scroll.bounds.width - 76 + 1) }
        // The ruler insets the document inside the clip view, so the text must be that much
        // narrower or its trailing edge runs under the minimap.
        #expect(scroll.convert(text.bounds, from: text).maxX <= scroll.contentView.frame.maxX + 1)
        #expect(text.string == source)
        if let retainedEditor { #expect(text === retainedEditor) }
        else { retainedEditor = text }
        let height = layout.usedRect(for: container).height
        if width == 350 { #expect(height > wideHeight) }
        else { wideHeight = height }
    }
}

@Test(arguments: [false, true])
@MainActor func sharedHeaderKeepsEditorAtTopAcrossPaneStates(dark: Bool) async throws {
    let workspace = Workspace()
    workspace.newDocument()
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace)
        .environment(\.colorScheme, dark ? .dark : .light))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 800), styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func editors(_ view: NSView) -> [NSTextView] {
        if let editor = view as? NSTextView { return [editor] }
        return view.subviews.flatMap(editors)
    }
    for (sidebar, preview, width) in [(true, true, 1250.0), (false, true, 900.0), (true, false, 1000.0), (false, false, 900.0)] {
        workspace.navigatorVisible = sidebar
        workspace.visible = preview
        window.setContentSize(NSSize(width: width, height: 800))
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let editor = try #require(editors(host).first)
        let scroll = try #require(editor.enclosingScrollView)
        let frame = scroll.convert(scroll.bounds, to: host)
        let top = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
        #expect(top >= 34 && top <= 46, "Editor top inset should be one shared header, got \(top)")
        #expect(frame.width >= 320)
        #expect(abs(frame.minX - 8) <= 1, "Editor starts at the 8-point gutter")
        #expect(frame.maxX <= width - (sidebar ? 228 : 8) + 1, "Editor must stop before the navigator on the right")
        if sidebar && preview, let path = ProcessInfo.processInfo.environment["SWIFTER_LAYOUT_CAPTURE"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path))
        }
    }
}

@Test @MainActor func closingUntitledCanCancelOrLeaveAnEmptyWorkspace() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let document = try #require(workspace.currentDocument)
    #expect(document.needsSaveConfirmation)
    workspace.close(document) { workspace.confirmDiscard($0, response: .alertSecondButtonReturn) }
    #expect(workspace.documentID == document.id)
    workspace.htmlSource = "old preview"
    workspace.htmlScriptsAllowed = true
    workspace.close(document) { workspace.confirmDiscard($0, response: .alertThirdButtonReturn) }
    #expect(workspace.documents.isEmpty)
    #expect(workspace.currentDocument == nil)
    #expect(workspace.previewPlugin == nil)
    #expect(!workspace.htmlScriptsAllowed)
    #expect(workspace.htmlSource == nil)
    #expect(workspace.confirmAllDocuments())
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
    host.frame = NSRect(x: 0, y: 0, width: 1250, height: 800)
    host.layoutSubtreeIfNeeded()
    workspace.newDocument()
    #expect(workspace.documents.count == 1)
    #expect(workspace.currentDocument?.text == "")
    #expect(workspace.currentDocument?.needsSaveConfirmation == true)
}

@Test @MainActor func closingSavedDocumentsPreservesSelectionAndCanReopen() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let first = try #require(workspace.currentDocument)
    first.fileURL = URL(fileURLWithPath: "/tmp/shibui-close-first.swift")
    let second = EditorDocument(text: "second", fileURL: URL(fileURLWithPath: "/tmp/shibui-close-second.swift"))
    workspace.documents.append(second)
    workspace.select(second)
    workspace.close(first) { _ in Issue.record("Unmodified saved file should not prompt"); return false }
    #expect(workspace.documentID == second.id)
    workspace.close(second)
    #expect(workspace.documents.isEmpty)
    workspace.load(URL(fileURLWithPath: #filePath))
    #expect(workspace.documents.count == 1)
    #expect(workspace.fileURL?.lastPathComponent == "ShibuiTests.swift")
}

@Test @MainActor func closeSavesChangesAndRetainsTabOnSaveFailure() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift")
    try Data("original".utf8).write(to: url)
    defer { do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup: \(error)") } }
    let workspace = Workspace()
    workspace.newDocument()
    workspace.load(url)
    let document = try #require(workspace.currentDocument)
    workspace.edited("saved edits")
    workspace.close(document) { workspace.confirmDiscard($0, response: .alertFirstButtonReturn) }
    #expect(try String(contentsOf: url, encoding: .utf8) == "saved edits")
    #expect(!workspace.documents.contains { $0.id == document.id })
    workspace.load(url)
    let reopened = try #require(workspace.currentDocument)
    workspace.edited("more edits")
    try Data("external edit".utf8).write(to: url)
    workspace.close(reopened) { workspace.confirmDiscard($0, response: .alertFirstButtonReturn) }
    #expect(workspace.documentID == reopened.id)
    #expect(workspace.error != nil)
    #expect(try String(contentsOf: url, encoding: .utf8) == "external edit")
}

@Test @MainActor func previewTabSharesSourceButClosesIndependently() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let doc = try #require(workspace.currentDocument)
    doc.fileURL = URL(fileURLWithPath: "/example.MMD")
    workspace.edited("flowchart LR\n A --> B")
    workspace.openPreviewTab(doc)
    workspace.openPreviewTab(doc)
    #expect(workspace.tabs.count == 2 && workspace.selectedTabID == doc.previewID)
    #expect(workspace.previewShowing && !workspace.visible && workspace.text == doc.text)
    workspace.close(.document(doc))
    #expect(workspace.tabs.map(\.id) == [doc.previewID] && doc.dirty)
    workspace.load(try #require(doc.fileURL))
    #expect(workspace.selectedTabID == doc.id && !workspace.previewShowing && workspace.documents.count == 1)
    workspace.close(.preview(doc))
    #expect(workspace.tabs.map(\.id) == [doc.id] && workspace.text == doc.text)
}

@Test @MainActor func tabsRetainIndependentUnsavedBuffers() throws {
    let workspace = Workspace()
    workspace.newDocument()
    let first = try #require(workspace.currentDocument)
    workspace.edited("first edited")
    let second = EditorDocument(text: "second")
    workspace.documents.append(second)
    workspace.select(second)
    workspace.edited("second edited")
    workspace.select(first)
    #expect(workspace.text == "first edited")
    #expect(workspace.dirty)
    #expect(second.text == "second edited")
    #expect(second.dirty)
}

@Test @MainActor func syntaxColorsDoNotOverrideStringAndCommentContents() {
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let coordinator = SwiftEditor.Coordinator(changed: { _ in })
    coordinator.view = view
    view.string = "let url = \"https://example.com/Type\"\n// let Type = 42\n@State var name: String"
    coordinator.highlight()
    let source = view.string as NSString
    #expect(view.textStorage?.attribute(.foregroundColor, at: source.range(of: "https").location, effectiveRange: nil) as? NSColor == .systemRed)
    #expect(view.textStorage?.attribute(.foregroundColor, at: source.range(of: "// let").location + 3, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    #expect(view.textStorage?.attribute(.foregroundColor, at: source.range(of: "@State").location, effectiveRange: nil) as? NSColor == .systemOrange)
    #expect(view.textStorage?.attribute(.foregroundColor, at: source.range(of: "String").location, effectiveRange: nil) as? NSColor == .systemTeal)
}

@Test @MainActor func hidingPreviewPreservesAutomaticPreference() {
    let workspace = Workspace()
    workspace.newDocument()
    workspace.automatic = true
    workspace.suspendPreview()
    #expect(workspace.automatic)
    workspace.automatic = false
    workspace.suspendPreview()
    #expect(!workspace.automatic)
}

@Test @MainActor func highlightHandlesUnlaidOutAndReplacedText() {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 600, height: 1000))
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
    let coordinator = SwiftEditor.Coordinator(changed: { _ in })
    coordinator.view = view
    for source in ["import SwiftUI\nstruct Probe {}", "let value = 42", ""] {
        view.string = source
        coordinator.highlight()
        #expect(view.string == source)
        if !source.isEmpty {
            #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .systemPurple)
        }
    }
}

@Test func saveRejectsExternalChanges() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Cleanup failed: \(error)") } }
    try Data("original".utf8).write(to: url)
    let (_, baseline) = try SourceFile.read(url)
    try Data("external".utf8).write(to: url)
    #expect(throws: ShibuiError.self) { try SourceFile.save("editor", to: url, baseline: baseline) }
    #expect(try String(contentsOf: url, encoding: .utf8) == "external")
}

@Test func projectBundlesAreOrdinaryFolders() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { do { try FileManager.default.removeItem(at: directory) } catch { Issue.record("Cleanup failed: \(error)") } }
    let bundle = directory.appendingPathComponent("Demo.xcodeproj")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
    try Data("not a project plist".utf8).write(to: bundle.appendingPathComponent("project.pbxproj"))
    let nodes = try FolderReader.read(directory)
    #expect(nodes.count == 1)
    #expect(nodes[0].children?.first?.name == "project.pbxproj")
}

@Test func swiftLiteralHighlightingAndNumericFormats() throws {
    let source = "let raw = #\"quote \" // not comment\"#\n/* outer /* inner */ still comment */\nlet hex = 0xFF; let exp = 1.2e-3"
    let tokens = try SyntaxHighlighter.tokens(in: source, language: .swift)
    let text = source as NSString
    let strings = tokens.filter { $0.kind == .string }.map { text.substring(with: $0.range) }
    let comments = tokens.filter { $0.kind == .comment }.map { text.substring(with: $0.range) }
    #expect(strings == ["#\"quote \" // not comment\"#"])
    #expect(comments == ["/* outer /* inner */ still comment */"])
    #expect(tokens.filter { $0.kind == .number }.map { text.substring(with: $0.range) } == ["0xFF", "1.2e-3"])
    let svg = "<!-- hidden --> <svg><path d=\"M0 0\"/></svg>"
    let markup = try SyntaxHighlighter.tokens(in: svg, language: .svg)
    #expect(markup.first?.kind == .comment)
    #expect(markup.filter { $0.kind == .type }.count == 3)
}

@Test @MainActor func namedThemeSyntaxMatchesAppearanceAndIconLoads() throws {
    for theme in ["Catppuccin", "Dracula", "Nord", "Gruvbox", "Tokyo Night", "One"].map(ThemeStore.shared.theme(named:)) {
        for dark in [false, true] {
            let background = ThemePalette.color(theme.palette(dark: dark).editor)
            let keyword = theme.color(for: .keyword, dark: dark)
            let string = theme.color(for: .string, dark: dark)
            #expect(keyword != background)
            #expect(string != background)
            #expect(keyword != string)
        }
        #expect(theme.color(for: .keyword, dark: false) != theme.color(for: .keyword, dark: true))
    }
    let icon = try #require(Bundle.main.url(forResource: "Shibui", withExtension: "icns", subdirectory: "Icons"))
    #expect(NSImage(contentsOf: icon) != nil)
}

@Test @MainActor func repeatedEditorTilingDoesNotShrinkOrOverlap() async throws {
    let host = NSHostingView(rootView: SwiftEditor(documentID: UUID(), initialText: String(repeating: "let longLine = 123456789\n", count: 80), changed: { _ in }))
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 450)
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> CodeScrollView? {
        (view as? CodeScrollView) ?? view.subviews.lazy.compactMap(find).first
    }
    let scroll = try #require(find(host))
    for width in [700.0, 430, 410, 650, 700] {
        scroll.setFrameSize(NSSize(width: width, height: 450))
        scroll.tile()
        let first = scroll.contentView.frame
        for _ in 0..<15 { scroll.tile() }
        #expect(scroll.contentView.frame == first)
        let map = try #require(scroll.subviews.first { $0 is CodeMapView })
        #expect(map.frame.minX >= scroll.contentView.frame.maxX)
        #expect(map.frame.maxX <= scroll.bounds.maxX + 1)
    }
}

@Test @MainActor func folderLabelDoubleClickExpandsAndCollapses() async throws {
    var expanded = false
    let disclosure = FolderDisclosure(name: "Sources", isExpanded: Binding(get: { expanded }, set: { expanded = $0 })) {
        Text("Editor.swift")
    }
    let host = NSHostingView(rootView: disclosure.frame(width: 210, alignment: .leading))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 210, height: 52), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(100))
    host.layoutSubtreeIfNeeded()
    let point = host.convert(NSPoint(x: 70, y: host.bounds.midY), to: nil)
    func click(count: Int) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
            window.sendEvent(event)
        }
    }
    for expected in [true, false] {
        try click(count: 1)
        #expect(expanded != expected)
        try click(count: 2)
        try await Task.sleep(for: .milliseconds(40))
        #expect(expanded == expected)
    }
}

@Test @MainActor func shellTranslucencyHonorsAccessibilityPreferences() {
    #expect(ShellAppearance.isTranslucent(glass: true, reduceTransparency: false))
    #expect(!ShellAppearance.isTranslucent(glass: false, reduceTransparency: false))
    #expect(!ShellAppearance.isTranslucent(glass: true, reduceTransparency: true))
    #expect(ShellAppearance.tintOpacity(0.2, increasedContrast: false) == 0.2)
    #expect(ShellAppearance.tintOpacity(5, increasedContrast: false) == ShellAppearance.tintRange.upperBound)
    #expect(ShellAppearance.tintOpacity(-1, increasedContrast: false) == ShellAppearance.tintRange.lowerBound)
    // Increase Contrast raises the theme wash so shell text stays legible over any wallpaper.
    #expect(ShellAppearance.tintOpacity(0, increasedContrast: true) >= 0.6)
    // Selection washes stay subtle in dark mode and clearly visible in light mode.
    #expect(ShellFill.opacity(.selected, dark: false) > ShellFill.opacity(.hover, dark: false))
    #expect(ShellFill.opacity(.selected, dark: true) > ShellFill.opacity(.hover, dark: true))
}

/// Opt-in visual capture of the full window (shell + cards) for appearance review.
/// Run with SWIFTER_SHELL_CAPTURE=<dir>; skipped otherwise.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTER_SHELL_CAPTURE"] != nil), arguments: [false, true])
@MainActor func captureTranslucentShell(dark: Bool) async throws {
    let directory = try #require(ProcessInfo.processInfo.environment["SWIFTER_SHELL_CAPTURE"])
    let workspace = Workspace()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift")
    try Data("import SwiftUI\n\nstruct Greeting: View {\n    let name: String\n    var body: some View {\n        Text(\"Hello, \\(name)!\")\n            .padding()\n    }\n}\n".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    workspace.open(url, line: 1, column: 1)
    workspace.newDocument()
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace).environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(600))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: directory).appendingPathComponent("shell-\(dark ? "dark" : "light").png"))
}


/// Opt-in capture of the git UI over a real temporary repository (SWIFTER_GIT_CAPTURE=<dir>).
@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTER_GIT_CAPTURE"] != nil), arguments: [false, true])
@MainActor func captureGitUI(dark: Bool) async throws {
    let directory = try #require(ProcessInfo.processInfo.environment["SWIFTER_GIT_CAPTURE"])
    let repo = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-git-ui-" + UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repo) }
    func git(_ args: [String]) throws {
        _ = try Git.runBlocking(["-c", "user.name=Ada Lovelace", "-c", "user.email=ada@example.com", "-c", "commit.gpgsign=false"] + args, in: repo, allowed: [0], timeout: 10, limit: 100_000)
    }
    try git(["init", "-q", "-b", "main"])
    let file = repo.appendingPathComponent("Greeting.swift")
    try (1...14).map { "let line\($0) = \($0)" }.joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
    try "notes\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "."]); try git(["commit", "-q", "-m", "Add greeting"])
    var lines = (1...14).map { "let line\($0) = \($0)" }
    lines[2] = "let line3 = 333"; lines.remove(at: 6); lines.append("let added = true")
    try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    try "scratch\n".write(to: repo.appendingPathComponent("Scratch.swift"), atomically: true, encoding: .utf8)

    let workspace = Workspace()
    workspace.folderURL = repo
    workspace.projectName = repo.lastPathComponent
    workspace.nodes = try FolderReader.read(repo)
    workspace.git.onReady = { [weak workspace] in workspace?.refreshGit() }
    workspace.git.reset(folder: repo)
    workspace.load(file)
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace).environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 520), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    for _ in 0..<60 where workspace.git.marks(for: file).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    try await Task.sleep(for: .milliseconds(500))
    host.layoutSubtreeIfNeeded()
    func scrolls(_ v: NSView) -> [CodeScrollView] { (v as? CodeScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
    var report = "host=\(host.bounds)\n"
    for sc in scrolls(host) {
        report += "scroll=\(sc.convert(sc.bounds, to: host)) ruler=\(String(describing: sc.verticalRulerView.map { $0.convert($0.bounds, to: host) })) clip=\(sc.contentView.convert(sc.contentView.bounds, to: host)) flipped=\(host.isFlipped)\n"
    }
    func dump(_ v: NSView, _ depth: Int) {
        let f = v.convert(v.bounds, to: host)
        if f.minY < 585, f.maxY > 560, f.minX < 280, f.maxX > 270 {
            report += String(repeating: " ", count: depth) + "\(type(of: v)) \(f)\n"
        }
        v.subviews.forEach { dump($0, depth + 1) }
    }
    dump(host, 0)
    try report.write(toFile: directory + "/frames-\(dark).txt", atomically: true, encoding: .utf8)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("git-\(dark ? "dark" : "light").png"))
    #expect(!workspace.git.marks(for: file).isEmpty)
}


/// Opt-in capture of the empty workspace with recents (SWIFTER_EMPTY_CAPTURE=<dir>).
/// Writes a recents list into an isolated defaults suite via the shared store's own file list.
@Test(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SWIFTER_EMPTY_CAPTURE"] != nil), arguments: [false, true])
@MainActor func captureEmptyWorkspace(dark: Bool) async throws {
    let directory = try #require(ProcessInfo.processInfo.environment["SWIFTER_EMPTY_CAPTURE"])
    // Seed the shared store with real paths so the recents list renders; restored afterwards.
    let store = RecentStore.shared
    let savedFolders = store.folders, savedFiles = store.files
    defer {
        store.clear(.folder); store.clear(.file)
        for url in savedFolders.reversed() { store.note(url, .folder) }
        for url in savedFiles.reversed() { store.note(url, .file) }
    }
    let tmp = FileManager.default.temporaryDirectory
    let sample = tmp.appendingPathComponent("shibui-empty-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: sample) }
    let fileA = sample.appendingPathComponent("Editor.swift"), fileB = sample.appendingPathComponent("README.md")
    try Data("a".utf8).write(to: fileA); try Data("b".utf8).write(to: fileB)
    store.note(sample, .folder); store.note(fileA, .file); store.note(fileB, .file)
    let workspace = Workspace()
    // A second state: a folder is open but no document is.
    let withFolder = ProcessInfo.processInfo.environment["SWIFTER_EMPTY_FOLDER"] != nil
    if withFolder {
        workspace.folderURL = sample
        workspace.projectName = "swifter"
        workspace.nodes = try FolderReader.read(sample)
        workspace.git.reset(folder: sample)
    }
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace).environment(\.colorScheme, dark ? .dark : .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(400))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("empty\(withFolder ? "-folder" : "")-\(dark ? "dark" : "light").png"))
}


@Test @MainActor func emptyTabStripSpaceBehavesLikeATitleBarButTabsAndButtonsDoNot() async throws {
    let workspace = Workspace()
    workspace.newDocument()
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    // Hit-test from the window's frame view, the way AppKit routes a click in the title bar area.
    let frameView = try #require(window.contentView?.superview)
    func hit(x: CGFloat, top: CGFloat) -> NSView? {
        let point = host.convert(NSPoint(x: x, y: host.isFlipped ? top : host.bounds.height - top), to: nil)
        return frameView.hitTest(frameView.convert(point, from: nil))
    }
    // Empty space between the last tab and the Preview/Terminal toggles: the draggable handle.
    let empty = try #require(hit(x: 640, top: 20))
    #expect(empty is WorkspaceView.TitleBarHandle.HandleView)
    #expect(empty.mouseDownCanMoveWindow, "the empty strip must drag the window")
    // A tab must stay a tab, not become part of the draggable handle.
    #expect(!(try #require(hit(x: 180, top: 20)) is WorkspaceView.TitleBarHandle.HandleView)) // tab spans 80–280
    // AppKit would move the window on a press-drag anywhere in the title bar's top 32pt, tabs
    // included, so automatic moving stays off and only the handle moves the window.
    #expect(!window.isMovable)

    // The handle itself: a double click zooms, a single click does not.
    let handle = try #require(empty as? WorkspaceView.TitleBarHandle.HandleView)
    UserDefaults.standard.set("Maximize", forKey: "AppleActionOnDoubleClick")
    defer { UserDefaults.standard.removeObject(forKey: "AppleActionOnDoubleClick") }
    let point = host.convert(NSPoint(x: 640, y: host.isFlipped ? 20 : host.bounds.height - 20), to: nil)
    func down(_ count: Int) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
    }
    let before = window.frame
    // A single press tracks a window drag until mouse up; queue the release so it returns.
    NSApp.postEvent(try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
    handle.mouseDown(with: try down(1))
    try await Task.sleep(for: .milliseconds(300))
    #expect(window.frame == before && !window.isZoomed, "a single click must not zoom")
    handle.mouseDown(with: try down(2))
    try await Task.sleep(for: .milliseconds(600))
    #expect(window.isZoomed || window.frame != before, "a double click must zoom the window")
}

@Test @MainActor func titleBarDoubleClickHonoursTheSystemPreference() async throws {
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 600, height: 400), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer { window.close() }
    let before = window.frame
    WorkspaceView.TitleBarHandle.performDoubleClick(on: window, preference: "None")
    try await Task.sleep(for: .milliseconds(300))
    #expect(window.frame == before && !window.isMiniaturized, "None must do nothing")
    WorkspaceView.TitleBarHandle.performDoubleClick(on: window, preference: "Maximize")
    try await Task.sleep(for: .milliseconds(600))
    #expect(window.isZoomed || window.frame != before)
}

/// Typing in a large plain-text file must not re-wrap the whole document: neither tiling the
/// editor nor the post-edit highlight may invalidate layout that is already up to date.
@Test @MainActor func typingInLargeTextDoesNotRelayoutTheDocument() async throws {
    final class Invalidations: NSObject, NSLayoutManagerDelegate {
        var count = 0
        func layoutManagerDidInvalidateLayout(_ sender: NSLayoutManager) { count += 1 }
    }
    let source = String(repeating: "lorem ipsum dolor sit amet, consectetur adipiscing elit\n", count: 2000)
    var saved = ""
    let host = NSHostingView(rootView: SwiftEditor(documentID: UUID(), initialText: source, changed: { saved = $0 }, language: .plain))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> CodeScrollView? { (view as? CodeScrollView) ?? view.subviews.lazy.compactMap(find).first }
    let scroll = try #require(find(host))
    let text = try #require(scroll.documentView as? NSTextView)
    let coordinator = try #require(text.delegate as? SwiftEditor.Coordinator)
    let layout = try #require(text.layoutManager), container = try #require(text.textContainer)
    text.insertText("typed ", replacementRange: NSRange(location: 60_000, length: 0))
    #expect(saved.hasPrefix("lorem") && saved.utf8.count == source.utf8.count + 6)
    layout.ensureLayout(for: container)
    let width = container.containerSize.width
    let invalidations = Invalidations()
    layout.delegate = invalidations
    scroll.tile()
    coordinator.highlight()
    host.layoutSubtreeIfNeeded()
    #expect(invalidations.count == 0)
    #expect(container.containerSize.width == width && container.widthTracksTextView)
    #expect(text.textStorage?.attribute(.foregroundColor, at: 60_002, effectiveRange: nil) as? NSColor == coordinator.foreground)
}


/// Loads the bundled preview page and waits for its renderer.
@MainActor private func previewPage() async throws -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = ZoomableWebView.make(configuration)
    web.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
    let url = try #require(Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Markdown"))
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    for _ in 0..<100 {
        if (try? await web.evaluateJavaScript("typeof window.renderDocument")) as? String == "function" { return web }
        try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("Preview page did not load")
    return web
}

@Test @MainActor func markdownRendersEveryMermaidDiagramType() async throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/mermaid-types.md")
    let source = try String(contentsOf: fixture, encoding: .utf8)
    let expected = source.components(separatedBy: "```mermaid").count - 1
    #expect(expected >= 33)
    let web = try await previewPage()
    let counts = try await web.callAsyncJavaScript("const r = await window.renderDocument(source, {}); return [r.diagrams, r.failed, document.querySelectorAll('.diagram > svg').length, new Set([...document.querySelectorAll('.diagram > svg')].map(e => e.getAttribute('class'))).size];", arguments: ["source": source], in: nil, contentWorld: .page)
    #expect(counts as? [Int] == [expected, 0, expected, expected])
}

@Test @MainActor func markdownRendersMathAndIsolatesBrokenDiagrams() async throws {
    let web = try await previewPage()
    // Mermaid ends a sequence message at ";": prose with one is retried as literal text.
    let source = """
    Inline $a^2 + b^2 = c^2$, prices $5 and $10, code `$x$`.

    $$
    \\int_0^1 x^2\\,dx = \\frac{1}{3}
    $$

    ```math
    \\mathscr{L} = \\sum_{i=1}^n i
    ```

    ```mermaid
    sequenceDiagram
        Reviewer->>RM: Human confirms rework; human records it manually
    ```

    ```mermaid
    %%{init: {"securityLevel": "loose"}}%%
    flowchart LR
        A[Go] --> B
        click A "https://example.com"
    ```

    ```mermaid
    not a diagram
    ```

    After the broken diagram.
    """
    let facts = try await web.callAsyncJavaScript("""
        const r = await window.renderDocument(source, {});
        const c = document.getElementById('content');
        await document.fonts.load('12px Temml', '\u{1D49C}');
        return [c.querySelectorAll('math').length, c.querySelectorAll('math[display=block]').length, c.querySelectorAll('mfrac').length,
                r.diagrams, r.failed, c.querySelectorAll('.diagram > svg').length, c.querySelectorAll('.diagram-error').length,
                c.querySelectorAll('.diagram a, .diagram [href]').length,
                Number(c.textContent.includes('prices $5 and $10')), Number(c.textContent.includes('rework; human records it manually')),
                Number(c.textContent.includes('After the broken diagram.')), Number(c.querySelector('pre > code.language-mermaid')?.textContent.includes('not a diagram') ?? false),
                Number(document.fonts.check('12px Temml'))];
        """, arguments: ["source": source], in: nil, contentWorld: .page)
    #expect(facts as? [Int] == [3, 2, 1, 3, 1, 2, 1, 0, 1, 1, 1, 1, 1], "got \(String(describing: facts))")
}

@Test @MainActor func previewsZoomWithCommandScrollOnly() async throws {
    let web = try await previewPage() as! ZoomableWebView
    #expect(web.allowsMagnification)
    func scroll(_ flags: CGEventFlags) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        event.flags = flags
        return try #require(NSEvent(cgEvent: event))
    }
    web.scrollWheel(with: try scroll([]))
    #expect(web.magnification == 1)
    web.scrollWheel(with: try scroll(.maskCommand))
    #expect(web.magnification > 1)
    for _ in 0..<40 { web.scrollWheel(with: try scroll(.maskControl)) }
    #expect(web.magnification == PreviewZoom.range.upperBound)

    // Native previews: a document larger than the pane opens fitted, then zooms the same way.
    let host = NSHostingView(rootView: ZoomableScrollView { Color.red.frame(width: 1200, height: 600) })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> MagnifyingScrollView? { (view as? MagnifyingScrollView) ?? view.subviews.lazy.compactMap(find).first }
    let native = try #require(find(host))
    native.layoutSubtreeIfNeeded()
    let fitted = native.magnification
    #expect(fitted < 0.4 && fitted >= PreviewZoom.range.lowerBound)
    native.scrollWheel(with: try scroll([]))
    #expect(native.magnification == fitted)
    native.scrollWheel(with: try scroll(.maskCommand))
    #expect(native.magnification > fitted)
}

@Test @MainActor func largeImagesOpenScaledToFitInBothPanes() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5000, pixelsHigh: 3500, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    let workspace = Workspace()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: WorkspaceView(workspace: workspace))
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    workspace.showPreview(for: url)
    try await Task.sleep(for: .milliseconds(500))
    window.contentView?.layoutSubtreeIfNeeded()
    func scrolls(_ view: NSView) -> [MagnifyingScrollView] { (view as? MagnifyingScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
    let panes = scrolls(try #require(window.contentView))
    #expect(panes.count == 2)
    for pane in panes {
        let document = try #require(pane.documentView?.frame)
        // The whole image is in view: its scaled size fits inside the pane.
        #expect(document.width * pane.magnification <= pane.contentSize.width + 1 && document.height * pane.magnification <= pane.contentSize.height + 1)
        #expect(pane.magnification < PreviewZoom.range.lowerBound)
    }
}

/// Drives the real tab strip with mouse events: a sideways drag reorders, a plain click selects.
@Test @MainActor func draggingATabReordersItAndAClickStillSelects() async throws {
    let workspace = Workspace()
    for _ in 0..<3 { workspace.newDocument() }
    let ids = workspace.documents.map(\.id)
    let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1250, height: 600), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(400))
    host.layoutSubtreeIfNeeded()
    // Tabs are 200pt wide and start past the traffic lights (x = 80); the strip's
    // tab band is 32pt tall on the bottom of a 40pt strip.
    func send(_ type: NSEvent.EventType, x: CGFloat) async throws {
        let point = host.convert(NSPoint(x: x, y: host.isFlipped ? 24 : host.bounds.height - 24), to: nil)
        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
        try await Task.sleep(for: .milliseconds(30))
    }
    #expect(workspace.tabs.map(\.id) == ids && workspace.selectedTabID == ids[2])

    // Click the first tab: it is selected, and nothing moves.
    try await send(.leftMouseDown, x: 120)
    try await send(.leftMouseUp, x: 120)
    #expect(workspace.selectedTabID == ids[0] && workspace.tabs.map(\.id) == ids)

    // Drag the first tab into the third slot, one slot at a time.
    try await send(.leftMouseDown, x: 120)
    for x in stride(from: 130.0, through: 550, by: 30) { try await send(.leftMouseDragged, x: x) }
    #expect(workspace.tabs.map(\.id) == [ids[1], ids[2], ids[0]])
    // And back again without releasing: the same drag keeps following the pointer.
    for x in stride(from: 540.0, through: 100, by: -30) { try await send(.leftMouseDragged, x: x) }
    try await send(.leftMouseUp, x: 100)
    #expect(workspace.tabs.map(\.id) == ids)
}

@Test func folderWatcherReportsNewFilesButNotExcludedFolders() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-watch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let hits = HitCounter()
    let watcher = try #require(FolderWatcher(root: root) { hits.increment() })
    try await Task.sleep(for: .seconds(1))
    let settled = hits.value // FSEvents may still report the setup mkdir
    try Data().write(to: root.appendingPathComponent("node_modules/ignored.js"))
    try await Task.sleep(for: .seconds(1))
    #expect(hits.value == settled)
    try Data().write(to: root.appendingPathComponent("added.txt"))
    for _ in 0..<30 where hits.value == settled { try await Task.sleep(for: .milliseconds(100)) }
    #expect(hits.value > settled)
    withExtendedLifetime(watcher) {}
}

private final class HitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}



@Test func droppedFilesBecomeShellQuotedPaths() {
    let urls = [URL(fileURLWithPath: "/tmp/plain-file_1.txt"), URL(fileURLWithPath: "/tmp/it's a file.txt"), URL(fileURLWithPath: "/tmp/$(rm -rf ~)")]
    #expect(TerminalDrop.text(for: urls) == #"/tmp/plain-file_1.txt '/tmp/it'\''s a file.txt' '/tmp/$(rm -rf ~)' "#)
}

@Test func terminalLinksResolveToFileAndLocation() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("shibui-link-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base.appendingPathComponent("src"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = base.appendingPathComponent("src/main.swift").standardizedFileURL
    try Data("x\n".utf8).write(to: file)
    #expect(TerminalLink.file("src/main.swift:12:4", base: base)! == (file, 12, 4))
    #expect(TerminalLink.file("./src/main.swift:7", base: base)! == (file, 7, 1))
    #expect(TerminalLink.file(file.path, base: URL(fileURLWithPath: "/"))! == (file, 1, 1))
    #expect(TerminalLink.file(file.absoluteString, base: base)! == (file, 1, 1))
    #expect(TerminalLink.file("src", base: base) == nil)            // folders go to the default opener
    #expect(TerminalLink.file("src/missing.swift:3", base: base) == nil)
    #expect(TerminalLink.file("https://example.com/a.swift", base: base) == nil)
}

@Test @MainActor func everyThemeHasAFullTerminalPalette() {
    for theme in ThemeStore.shared.themes { for dark in [false, true] {
        let ansi = theme.ansi(dark: dark)
        #expect(ansi.count == 16, "\(theme.name) \(dark)")
        #expect(ansi.allSatisfy { $0.count == 6 && UInt32($0, radix: 16) != nil }, "\(theme.name) \(dark)")
    } }
}

@Test @MainActor func bundledThemesLoadCompletely() throws {
    let empty = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = ThemeStore(bundled: ThemeStore.shared.bundled, user: empty)
    #expect(store.errors.isEmpty, "\(store.errors)")
    #expect(store.themes.map(\.name) == ["System", "Black", "Catppuccin", "Dracula", "Dusk", "Forest", "Gruvbox", "Nord", "Ocean", "One", "Tokyo Night"])
    let kinds: [SyntaxToken.Kind] = [.keyword, .string, .number, .type, .attribute, .call, .comment]
    for theme in store.themes {
        for variant in [theme.light, theme.dark] {
            #expect(variant.syntax.count == 7 && kinds.allSatisfy { variant.syntax[$0] != nil }, "\(theme.name)")
            #expect(variant.ansi.count == 16, "\(theme.name)")
        }
    }
    #expect(store.theme(named: "Nope").name == "System")
}

@Test @MainActor func userThemesOverrideAndInvalidFilesAreSkipped() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func variant(editor: String = "#123abc", keyword: String = "systemRed") -> String {
        let ansi = Array(repeating: "\"#000000\"", count: 16).joined(separator: ",")
        return """
        {"editor":"\(editor)","text":"FFFFFF","accent":"#ff0000","surface":"#000000","syntax":{"keyword":"\(keyword)","string":"#00FF00",
        "number":"#0000FF","type":"#111111","attribute":"#222222","call":"#333333","comment":"secondaryLabelColor"},"ansi":[\(ansi)]}
        """
    }
    func write(_ file: String, _ text: String) throws { try Data(text.utf8).write(to: dir.appending(path: file)) }
    try write("a.json", #"{"name":"  Ocean ","dark":\#(variant())}"#)
    try write("b.json", #"{"name":"Ocean","light":\#(variant(editor: "#FFFFFF"))}"#)
    try write("c.json", #"{"name":"Bad hex","light":\#(variant(editor: "#fff}</style><script>"))}"#)
    try write("d.json", #"{"name":"Bad system","light":\#(variant(keyword: "controlAccentColor"))}"#)
    try write("e.json", "not json")
    try write("f.json", String(repeating: " ", count: 64 * 1024 + 1))
    try write("g.json", #"{"name":"","light":\#(variant())}"#)
    try write("h.txt", "ignored")
    try write("target.data", #"{"name":"Via link","light":\#(variant())}"#)
    try FileManager.default.createSymbolicLink(at: dir.appending(path: "i.json"), withDestinationURL: dir.appending(path: "target.data"))
    let store = ThemeStore(bundled: ThemeStore.shared.bundled, user: dir)
    #expect(store.themes.count == 11)
    #expect(!store.themes.contains { $0.name == "Via link" })
    let ocean = store.theme(named: "Ocean")
    // User theme replaced the bundled one; the missing light variant falls back to dark; hex is normalized.
    #expect(ocean.light == ocean.dark)
    #expect(ocean.palette(dark: false).editor == "123ABC")
    #expect(ocean.color(for: .keyword) == .systemRed)
    #expect(ocean.color(for: .string) == ThemePalette.color("00FF00"))
    #expect(store.errors.map { String($0.prefix(while: { $0 != ":" })) } == ["b.json", "c.json", "d.json", "e.json", "f.json", "g.json", "i.json"])
    // A changed file reloads as a different (non-equal) theme under the same name.
    try write("a.json", #"{"name":"Ocean","dark":\#(variant(editor: "#000001"))}"#)
    store.reload()
    #expect(store.theme(named: "Ocean").palette(dark: true).editor == "000001")
    #expect(store.theme(named: "Ocean") != ocean)
}

@MainActor @Test func bundledThemesExportOnlyIntoEmptyFolder() throws {
    let user = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: user) }
    let store = ThemeStore(bundled: ThemeStore.shared.bundled, user: user)
    try store.exportBundledIfEmpty()
    let names = { Set(try FileManager.default.contentsOfDirectory(atPath: user.path)) }
    #expect(try names().contains("system.json") && names().contains("nord.json"))
    try FileManager.default.removeItem(at: user.appending(path: "nord.json"))
    try "{}".write(to: user.appending(path: "system.json"), atomically: true, encoding: .utf8)
    try store.exportBundledIfEmpty()
    #expect(try !names().contains("nord.json"))
    #expect(try String(contentsOf: user.appending(path: "system.json"), encoding: .utf8) == "{}")
}

@Test @MainActor func markdownTaskListsRenderCheckboxes() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 600), configuration: configuration)
    let url = try #require(Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Markdown"))
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    for _ in 0..<100 where try await web.evaluateJavaScript("typeof window.renderDocument") as? String != "function" {
        try await Task.sleep(for: .milliseconds(100))
    }
    let source = "- [ ] open\n- [x] done\n- [ ]\n- [X]\n* [ ] star\n1. [ ] ordered\n\n  - [ ] nested\n\n[ ] prose"
    let boxes = try await web.callAsyncJavaScript("await window.renderDocument(source); return Array.from(document.querySelectorAll('li > .task, li > p > .task'), e => e.getAttribute('aria-checked') + e.textContent + (e.getBoundingClientRect().width > 0)).join(' ')", arguments: ["source": source], in: nil, contentWorld: .page)
    #expect(boxes as? String == "false☐true true☑true false☐true true☑true false☐true false☐true false☐true")
    #expect(try await web.evaluateJavaScript("document.querySelector('#content > p').textContent") as? String == "[ ] prose")
}

@Test func sqliteReaderIsReadOnlyAndCapped() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
    defer { try? FileManager.default.removeItem(at: url) }
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [url.path, "CREATE TABLE \"a\"\"b\"(id INTEGER, name TEXT); WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<600) INSERT INTO \"a\"\"b\" SELECT i, CASE WHEN i=1 THEN NULL ELSE 'x' END FROM n;"]
    try setup.run(); setup.waitUntilExit()
    let reader = try SQLiteReader(url: url)
    #expect(try reader.tables() == ["a\"b"])
    let all = try reader.query("SELECT * FROM " + SQLiteReader.quoted("a\"b"))
    #expect(all.header == ["id", "name"] && all.rows.count == SQLiteReader.rowLimit && all.truncated)
    #expect(all.rows[0] == ["1", nil])
    #expect(throws: (any Error).self) { try reader.query("DELETE FROM \"a\"\"b\"") }
    #expect(try reader.query("SELECT count(*) FROM \"a\"\"b\"").rows == [["600"]])
    let text = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
    try Data("not a database".utf8).write(to: text)
    defer { try? FileManager.default.removeItem(at: text) }
    #expect(throws: (any Error).self) { try SQLiteReader(url: text) }
}

@Test @MainActor func sessionSnapshotRoundTripsAndSkipsMissingFiles() throws {
    let suite = "Shibui.Session.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("a.swift"), b = dir.appendingPathComponent("b.swift")
    try "let a = 1\n".write(to: a, atomically: true, encoding: .utf8)
    try "let b = 2\nlet c = 3\n".write(to: b, atomically: true, encoding: .utf8)
    let source = Workspace()
    source.recordsRecents = true
    source.load(a); source.load(b)
    source.documents[0].caret = (1, 5)
    source.currentDocument?.caret = (2, 4)
    SessionSnapshot.save([source], to: defaults)
    SessionSnapshot.save([], to: defaults) // an empty save keeps the previous session
    let saved = try #require(SessionSnapshot.load(from: defaults).first)
    #expect(saved.files.map(\.url.lastPathComponent) == ["a.swift", "b.swift"] && saved.selected?.lastPathComponent == "b.swift")
    #expect(saved.files.map(\.line) == [1, 2] && saved.files.map(\.column) == [5, 4])
    let restored = Workspace()
    saved.apply(to: restored)
    #expect(restored.documents.map { $0.initialReveal.map { [$0.line, $0.column] } } == [[1, 5], [2, 4]])
    #expect(restored.currentDocument?.fileURL?.lastPathComponent == "b.swift")
    try FileManager.default.removeItem(at: a)
    let target = Workspace()
    saved.apply(to: target)
    #expect(target.documents.compactMap(\.fileURL?.lastPathComponent) == ["b.swift"])
}

@Test @MainActor func commandPaletteListsEnabledMenuLeavesWithShortcuts() {
    let main = NSMenu()
    main.addItem(withTitle: "App", action: nil, keyEquivalent: "").submenu = NSMenu()
    let file = NSMenuItem(title: "File", action: nil, keyEquivalent: ""); file.submenu = NSMenu(title: "File"); main.addItem(file)
    let save = file.submenu!.addItem(withTitle: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
    save.target = NSApp; save.keyEquivalentModifierMask = [.command, .shift]
    file.submenu!.addItem(.separator())
    let off = file.submenu!.addItem(withTitle: "Off", action: nil, keyEquivalent: ""); off.isEnabled = false
    file.submenu!.autoenablesItems = false
    let items = CommandPaletteItem.commands(in: main)
    #expect(items.map(\.title) == ["File › Save"])
    #expect(items.first?.shortcut == "⇧⌘S")
}

@Test @MainActor func previewSurvivesTabSwitchesAndCatchesUpWhileHidden() async throws {
    let workspace = Workspace()
    let document = EditorDocument(text: "# One", fileURL: URL(fileURLWithPath: "/tmp/warm.md"))
    workspace.documents.append(document)
    workspace.tabOrder.append(document.id)
    workspace.openPreviewTab(document)
    func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<60 where !ready() { try await Task.sleep(for: .milliseconds(100)) }
    }
    try await wait { workspace.markdownSource == "# One" }
    #expect(workspace.markdownSource == "# One" && workspace.previewShowing)
    // Editor tab of the same document: the preview is hidden but stays mounted with its output.
    workspace.select(document)
    #expect(!workspace.previewShowing && workspace.previewMounted && workspace.markdownSource == "# One")
    // Back to the preview tab with no edits: nothing is re-rendered.
    workspace.select(document, asPreview: true)
    #expect(workspace.markdownSource == "# One" && workspace.status != "Rendering preview...")
    // Edit while the preview tab is in the background: it catches up after the idle delay.
    workspace.select(document)
    document.text = "# Two"
    workspace.changed()
    try await Task.sleep(for: .milliseconds(800))
    #expect(workspace.markdownSource == "# One")
    try await wait { workspace.markdownSource == "# Two" }
    #expect(workspace.markdownSource == "# Two")
    await workspace.shutdown()
}

@Test @MainActor func verticalDividerReportsWholeDragInSwiftUIDirection() throws {
    let divider = ResizeCursorRegion.CursorView(frame: NSRect(x: 0, y: 0, width: 100, height: 8))
    divider.axis = .vertical
    var live: [CGFloat] = [], final: CGFloat?
    divider.drag = { live.append($0) }
    divider.dragEnded = { final = $0 }
    func mouse(_ kind: NSEvent.EventType, _ y: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: kind, location: CGPoint(x: 50, y: y), modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    divider.mouseDown(with: try mouse(.leftMouseDown, 50))
    divider.mouseDragged(with: try mouse(.leftMouseDragged, 40))
    divider.mouseDragged(with: try mouse(.leftMouseDragged, 30))
    divider.mouseUp(with: try mouse(.leftMouseUp, 30))
    #expect(live == [10, 20] && final == 20) // pointer moved down 20pt in window coordinates
}

@Test @MainActor func workspaceHostSwitchesAndClosesWorkspacesInOneWindow() async {
    let host = WorkspaceHost()
    let first = host.active
    let second = host.add()
    #expect(host.all.count == 2 && host.active === first)
    second.focusWindow() // "already open" paths switch workspace instead of focusing a window
    #expect(host.active === second)
    host.cycle(1)
    #expect(host.active === first)
    await host.close(second)
    #expect(host.all.count == 1 && host.active === first)
    await host.close(first) // the window always keeps one workspace
    #expect(host.all.count == 1 && host.active !== first && first.host === host)
}

@Test func markdownInlinesLocalImagesOnly() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("img"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data([1, 2, 3]).write(to: folder.appendingPathComponent("img/a b.png"))
    try Data([4]).write(to: folder.deletingLastPathComponent().appendingPathComponent("outside.png"))
    let out = MarkdownPreviewPlugin.inlineImages("![x](img/a%20b.png) ![y](../outside.png) ![z](https://e.com/z.png)",
                                                 file: folder.appendingPathComponent("README.md"))
    #expect(out == "![x](data:image/png;base64,AQID) ![y](../outside.png) ![z](https://e.com/z.png)")
}

struct TabStripLayoutTests {
    @Test func shrinksThenGoesIconOnlyThenScrolls() {
        let roomy = TabStripLayout(count: 3, selected: 0, available: 900)
        #expect(roomy.widths == [200, 200, 200]); #expect(!roomy.compact); #expect(!roomy.scrolls)
        let shared = TabStripLayout(count: 5, selected: 0, available: 600)
        #expect(shared.widths == Array(repeating: 120, count: 5)); #expect(!shared.scrolls)
        let icons = TabStripLayout(count: 8, selected: 2, available: 600)
        #expect(icons.compact); #expect(icons.widths[2] == 160); #expect(!icons.scrolls)
        // Icon tabs take the leftover room rather than leaving a gap at the end of the strip.
        #expect(abs(icons.widths.reduce(0, +) - 600) < 0.01); #expect(icons.widths[0] > 40)
        let many = TabStripLayout(count: 30, selected: 29, available: 600)
        #expect(many.scrolls)
        #expect(icons.slot(at: 130) == 2); #expect(icons.slot(at: 5000) == 7); #expect(icons.slot(at: -3) == 0)
    }
}


