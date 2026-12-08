import SwiftUI
import WebKit

/// Web previews zoom by trackpad pinch (and smart-zoom double tap), and by scrolling with ⌘ or
/// ⌃ held, centred on the pointer.
final class ZoomableWebView: WKWebView {
    static func make(_ configuration: WKWebViewConfiguration) -> ZoomableWebView {
        let view = ZoomableWebView(frame: .zero, configuration: configuration)
        view.allowsMagnification = true
        return view
    }
    override func scrollWheel(with event: NSEvent) {
        guard let scale = PreviewZoom.scale(magnification, for: event) else { return super.scrollWheel(with: event) }
        setMagnification(scale, centeredAt: convert(event.locationInWindow, from: nil))
    }
}

enum PreviewZoom {
    static let range: ClosedRange<CGFloat> = 0.25...8
    /// New magnification for a ⌘/⌃ scroll, or nil when the event is an ordinary scroll.
    static func scale(_ current: CGFloat, for event: NSEvent) -> CGFloat? {
        guard !event.modifierFlags.intersection([.command, .control]).isEmpty else { return nil }
        // Wheel notches report whole lines; trackpads report points.
        let step = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 200 : 20)
        return min(range.upperBound, max(range.lowerBound, current * (1 + min(0.5, max(-0.5, step)))))
    }
}

/// Native previews (images) take the same gestures as the web ones.
final class MagnifyingScrollView: NSScrollView {
    private var fitted = false
    override func scrollWheel(with event: NSEvent) {
        guard let scale = PreviewZoom.scale(magnification, for: event) else { return super.scrollWheel(with: event) }
        setMagnification(scale, centeredAt: contentView.convert(event.locationInWindow, from: nil))
    }
    override func layout() {
        super.layout()
        fitIfNeeded()
    }
    /// Opens with the whole document in view, once both sizes are known; never enlarges a small one.
    /// A large image may need more than the usual zoom-out limit, so the limit drops to the fit.
    func fitIfNeeded() {
        guard !fitted, contentSize.width > 0, contentSize.height > 0, let document = documentView?.frame, document.width > 0, document.height > 0 else { return }
        fitted = true
        let fit = min(contentSize.width / document.width, contentSize.height / document.height)
        guard fit < 1 else { return }
        minMagnification = min(PreviewZoom.range.lowerBound, fit)
        magnify(toFit: document)
    }
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if document.width < rect.width { rect.origin.x = (document.width - rect.width) / 2 }
        if document.height < rect.height { rect.origin.y = (document.height - rect.height) / 2 }
        return rect
    }
}

struct ZoomableScrollView<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> MagnifyingScrollView {
        let scroll = MagnifyingScrollView()
        scroll.contentView = CenteringClipView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = PreviewZoom.range.lowerBound
        scroll.maxMagnification = PreviewZoom.range.upperBound
        scroll.documentView = NSHostingView(rootView: content())
        return scroll
    }
    func updateNSView(_ scroll: MagnifyingScrollView, context: Context) {
        guard let host = scroll.documentView as? NSHostingView<Content> else { return }
        host.rootView = content()
        host.setFrameSize(host.fittingSize)
        // The document only gets its size here, after the first layout pass.
        scroll.fitIfNeeded()
    }
}

struct HTMLDocumentPreview: NSViewRepresentable {
    let source: String
    let scriptsAllowed: Bool
    @AppStorage("editor.theme") private var theme = "System"
    @Environment(\.colorScheme) private var colorScheme

    static func page(source: String, scriptsAllowed: Bool, background: String = "FFFFFF") -> String {
        let escaped = source.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let scripts = scriptsAllowed ? "'unsafe-inline'" : "'none'"
        let sandbox = scriptsAllowed ? "allow-scripts" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src \(scripts); style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; frame-src about:; object-src 'none'; base-uri 'none'; form-action 'none'">
        <style>html,body{margin:0;height:100%;background:#\(background)}iframe{border:0;width:100%;height:100%;display:block}</style>
        </head><body><iframe title="Document preview" sandbox="\(sandbox)" srcdoc="\(escaped)"></iframe></body></html>
        """
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = ZoomableWebView.make(configuration)
        view.navigationDelegate = context.coordinator
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let palette = ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark)
        let styledSource = "<style>:where(html,body){background:#\(palette.preview);color:#\(palette.text)}</style>" + source
        guard context.coordinator.source != styledSource || context.coordinator.allowed != scriptsAllowed else { return }
        context.coordinator.source = styledSource
        context.coordinator.allowed = scriptsAllowed
        view.loadHTMLString(Self.page(source: styledSource, scriptsAllowed: scriptsAllowed, background: palette.preview), baseURL: nil)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var source: String?
        var allowed = false
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let address = action.request.url?.absoluteString
            decisionHandler(action.navigationType == .other && ["about:blank", "about:srcdoc"].contains(address ?? "") ? .allow : .cancel)
        }
    }
}

struct MarkdownPreview: NSViewRepresentable {
    let source: String
    var diagramOnly = false
    var parquet = false
    /// Hosts draw.io's own offline viewer (`drawio.html`) instead of the Markdown renderer.
    var drawio = false
    let completed: (String?) -> Void
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("editor.font") private var font = "System Monospaced"
    @AppStorage("editor.size") private var fontSize = 14.0
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(completed: completed) }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = ZoomableWebView.make(configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.rendererView = view
        guard let url = Bundle.main.url(forResource: drawio ? "drawio" : "index", withExtension: "html", subdirectory: "Markdown") else {
            Task { @MainActor in completed("Offline preview assets are missing. Rebuild the application.") }
            return view
        }
        context.coordinator.documentURL = url
        context.coordinator.source = source
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.completed = completed
        let palette = ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark)
        let style = palette.web(font: font, size: fontSize, dark: colorScheme == .dark)
        context.coordinator.diagramOnly = diagramOnly
        context.coordinator.parquet = parquet
        context.coordinator.drawio = drawio
        let key = "\(parquet)|\(drawio)|\(diagramOnly)|\(palette)|\(font)|\(fontSize)|\(colorScheme)"
        context.coordinator.update(source, style: style, styleKey: key)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.generation += 1
        coordinator.watchdog?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        weak var rendererView: WKWebView?
        var documentURL: URL?
        var source = ""
        var ready = false
        var diagramOnly = false
        var parquet = false
        var drawio = false
        var style: [String: Any] = [:]
        var styleKey = ""
        var generation = 0
        var watchdog: Task<Void, Never>?
        var completed: (String?) -> Void
        init(completed: @escaping (String?) -> Void) { self.completed = completed }

        func update(_ text: String, style: [String: Any] = [:], styleKey: String = "") {
            guard text != source || self.styleKey != styleKey else { return }
            source = text
            self.style = style
            self.styleKey = styleKey
            if ready { render() }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            render()
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.navigationType == .other && navigationAction.request.url == documentURL ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { completed(error.localizedDescription) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { completed(error.localizedDescription) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { completed("Markdown renderer stopped. Refresh the preview to retry.") }

        func render() {
            generation += 1
            let ticket = generation
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, self.generation == ticket else { return }
                self.generation += 1
                self.rendererView?.stopLoading()
                self.completed("Rendering exceeded 15 seconds. Simplify the document or diagram and refresh.")
            }
            Task { [weak self] in
                guard let self, let view = self.rendererView else { return }
                do {
                    let script = self.parquet ? "return await window.renderParquet(source, style);"
                        : self.drawio ? "return await window.renderDrawio(source);"
                        : "return await window.renderDocument(source, style, diagramOnly);"
                    _ = try await view.callAsyncJavaScript(script, arguments: ["source": self.source, "style": self.style, "diagramOnly": self.diagramOnly], in: nil, contentWorld: .page)
                    guard self.generation == ticket else { return }
                    self.watchdog?.cancel()
                    self.completed(nil)
                } catch {
                    guard self.generation == ticket else { return }
                    self.watchdog?.cancel()
                    // WebKit's description is only "A JavaScript exception occurred".
                    self.completed((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
                }
            }
        }
    }
}
