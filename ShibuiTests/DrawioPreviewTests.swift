import Foundation
import AppKit
import Testing
import WebKit
@testable import Shibui

/// draw.io's own offline viewer in WebKit: built-in stencil libraries draw, nothing but https images hits the network.
@MainActor struct DrawioPreviewTests {
    static func viewer() async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let url = try #require(Bundle.main.url(forResource: "drawio", withExtension: "html", subdirectory: "Markdown"))
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<100 where try await web.evaluateJavaScript("typeof window.renderDrawio + typeof GraphViewer") as? String != "functionfunction" {
            try await Task.sleep(for: .milliseconds(100))
        }
        return web
    }

    static func cell(_ id: String, _ style: String, x: Int = 0) -> String {
        "<mxCell id=\"\(id)\" value=\"\(id)\" style=\"\(style)\" vertex=\"1\" parent=\"1\"><mxGeometry x=\"\(x)\" width=\"80\" height=\"60\" as=\"geometry\"/></mxCell>"
    }

    @Test func drawsBuiltInStencilsOffline() async throws {
        let web = try await Self.viewer()
        let page = { (name: String, cells: String) in
            "<diagram name=\"\(name)\"><mxGraphModel><root><mxCell id=\"0\"/><mxCell id=\"1\" parent=\"0\"/>\(cells)</root></mxGraphModel></diagram>"
        }
        let source = "<mxfile>" + page("Stencils", Self.cell("flow", "shape=mxgraph.flowchart.document;") + Self.cell("aws", "shape=mxgraph.aws4.lambda_function;", x: 120)
            + Self.cell("cisco", "shape=mxgraph.cisco19.router;", x: 240)) + page("Second", Self.cell("plain", "rounded=1;")) + "</mxfile>"
        let result = try await web.callAsyncJavaScript("return await window.renderDrawio(source)", arguments: ["source": source], in: nil, contentWorld: .page) as? [String: Any]
        #expect(result?["pages"] as? Int == 2)
        // An unresolved shape falls back to a plain <rect>; each stencil draws its own <path>.
        let shapes = try await web.evaluateJavaScript("[document.querySelectorAll('#content svg path').length, document.querySelectorAll('#content svg rect').length, document.querySelectorAll('#content svg text').length].join(',')") as? String
        #expect(shapes == "3,0,3")
        let blocked = try await web.callAsyncJavaScript("try { await fetch('https://example.com/blocked'); return false } catch { return true }", arguments: [:], in: nil, contentWorld: .page)
        #expect(blocked as? Bool == true)
    }

    @Test func remoteImagesUseHTTPSOnly() async throws {
        let web = try await Self.viewer()
        let csp = try await web.evaluateJavaScript("document.querySelector('meta[http-equiv]').content") as? String ?? ""
        #expect(csp.contains("img-src data: blob: https:;") && csp.contains("connect-src 'none'"))
        let source = "<mxGraphModel><root><mxCell id=\"0\"/><mxCell id=\"1\" parent=\"0\"/>" + Self.cell("img", "shape=image;image=https://example.com/icon.png;") + "</root></mxGraphModel>"
        _ = try await web.callAsyncJavaScript("return await window.renderDrawio(source)", arguments: ["source": source], in: nil, contentWorld: .page)
        #expect(try await web.evaluateJavaScript("document.querySelector('#content svg image').getAttribute('xlink:href') || document.querySelector('#content svg image').getAttribute('href')") as? String == "https://example.com/icon.png")
    }

    @Test func embeddedIconsWithBase64MarkerDraw() async throws {
        let web = try await Self.viewer()
        // A 1×1 PNG written the way some generators do, with ";base64" inside the style.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let source = "<mxGraphModel><root><mxCell id=\"0\"/><mxCell id=\"1\" parent=\"0\"/>" + Self.cell("icon", "shape=image;image=data:image/png;base64,\(png);") + "</root></mxGraphModel>"
        _ = try await web.callAsyncJavaScript("return await window.renderDrawio(source)", arguments: ["source": source], in: nil, contentWorld: .page)
        let href = try await web.evaluateJavaScript("const i = document.querySelector('#content svg image'); i.getAttribute('xlink:href') || i.getAttribute('href')") as? String
        #expect(href == "data:image/png;base64,\(png)")
    }

    @Test func rejectsInvalidDiagrams() async throws {
        let web = try await Self.viewer()
        for (source, message) in [("<nope", "not valid"), ("<svg/>", "no diagram pages")] {
            do {
                _ = try await web.callAsyncJavaScript("return await window.renderDrawio(source)", arguments: ["source": source], in: nil, contentWorld: .page)
                Issue.record("\(source) rendered")
            } catch {
                #expect(((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? "").contains(message))
            }
        }
    }
}

