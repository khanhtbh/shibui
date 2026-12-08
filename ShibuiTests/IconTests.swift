import AppKit
import SwiftUI
import Testing
@testable import Shibui

@MainActor
struct IconTests {
    @Test func extensionsMapToKinds() {
        #expect(FileKind.detect("swift") == .code)
        #expect(FileKind.detect("MD") == .text)
        #expect(FileKind.detect("json") == .config)
        #expect(FileKind.detect("sh") == .shell)
        #expect(FileKind.detect("png") == .image)
        #expect(FileKind.detect("zzz") == .generic)
    }

    @Test func folderSymbolsExist() {
        #expect(LucideSymbol.allCases.contains(.folder))
        #expect(LucideSymbol.allCases.contains(.folderOpen))
    }

    private func render<V: View>(_ view: V, size: CGFloat, dark: Bool) -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).frame(width: size, height: size))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(x: 0, y: 0, width: size, height: size)
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    private func hasInk(_ rep: NSBitmapImageRep) -> Bool {
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { return true }
        }
        return false
    }

    private var samples: [(String, AnyView)] {
        ["swift", "md", "json", "png", "sh", "csv", "bin", "xcodeproj"].map {
            ($0, AnyView(FileTypeIcon(url: URL(fileURLWithPath: "/tmp/a.\($0)"))))
        } + [("folder", AnyView(FolderGlyph(open: false))), ("folder-open", AnyView(FolderGlyph(open: true)))]
    }

    @Test func iconsRenderNonBlank() {
        for dark in [false, true] {
            for (name, view) in samples { #expect(hasInk(render(view, size: 16, dark: dark)), "\(name) dark=\(dark)") }
        }
    }

    @Test func captureContactSheet() throws {
        guard ProcessInfo.processInfo.environment["SWIFTER_ICON_CAPTURE"] != nil else { return }
        try FileManager.default.createDirectory(atPath: "/tmp/shibui-icons", withIntermediateDirectories: true)
        for dark in [false, true] {
            let sheet = NSImage(size: CGSize(width: samples.count * 48 + 16, height: 100))
            sheet.lockFocus()
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
            NSRect(origin: .zero, size: sheet.size).fill()
            for (i, (_, view)) in samples.enumerated() {
                for (row, size) in [CGFloat(16), 32].enumerated() {
                    render(view, size: size, dark: dark).draw(in: NSRect(x: 16 + i * 48, y: 56 - row * 40, width: Int(size), height: Int(size)))
                }
            }
            sheet.unlockFocus()
            let png = NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: "/tmp/shibui-icons/contact-\(dark ? "dark" : "light").png"))
        }
    }
}
