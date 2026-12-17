import AppKit
import SwiftUI

enum GlassShapeKind: Equatable {
    case capsule
    case rectangle
    case roundedRect(CGFloat)
}

struct GlassShape: Shape {
    let kind: GlassShapeKind

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .capsule:
            return Capsule().path(in: rect)
        case .rectangle:
            return Rectangle().path(in: rect)
        case .roundedRect(let radius):
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
    }
}

/// Window appearance model, after the "translucent shell, opaque content cards" pattern:
/// the sidebar and tab strip sit on a frosted behind-window material that lets the desktop
/// color through; editor, preview and terminal are opaque cards. Follows the HIG: Liquid Glass
/// only for floating controls, standard materials for the background, never glass in content.
enum ShellAppearance {
    static let tintRange: ClosedRange<Double> = 0...0.6
    static let defaultTint = 0.2
    /// Corner radius shared by the content card and the selected tab that joins it.
    static let cardRadius: CGFloat = 12
    /// Height of the top strip that holds traffic lights, tabs and pane controls.
    static let tabStripHeight: CGFloat = 40
    /// Leading space reserved for the window's traffic-light buttons (they end at x = 69).
    static let trafficLightInset: CGFloat = 80

    /// Theme wash over the frosted shell. Increase Contrast raises it for legibility.
    static func tintOpacity(_ tint: Double, increasedContrast: Bool) -> Double {
        let clamped = min(tintRange.upperBound, max(tintRange.lowerBound, tint))
        return increasedContrast ? max(clamped, 0.6) : clamped
    }

    static func isTranslucent(glass: Bool, reduceTransparency: Bool) -> Bool { glass && !reduceTransparency }
}

/// Soft highlight used on the shell for selection, hover and input fields — a white wash
/// in light mode and a faint light wash in dark mode, like the reference sidebars.
struct ShellFill: ViewModifier {
    enum Level { case hover, field, selected }
    let level: Level
    var kind: GlassShapeKind = .roundedRect(7)
    var visible = true
    /// Adds a faint drop shadow, for the selected tab.
    var raised = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("appearance.glass") private var glass = true

    static func opacity(_ level: Level, dark: Bool) -> Double {
        switch (level, dark) {
        case (.hover, false): 0.35
        case (.field, false): 0.45
        case (.selected, false): 0.7
        case (.hover, true): 0.06
        case (.field, true): 0.08
        case (.selected, true): 0.14
        }
    }

    func body(content: Content) -> some View {
        let shape = GlassShape(kind: kind)
        let dark = colorScheme == .dark
        // On an opaque shell a white wash vanishes in light mode; use a neutral tone instead.
        let opaqueShell = !ShellAppearance.isTranslucent(glass: glass, reduceTransparency: reduceTransparency)
        let color: Color = opaqueShell && !dark ? .black : .white
        let opacity = opaqueShell && !dark ? Self.opacity(level, dark: true) : Self.opacity(level, dark: dark)
        content
            .background {
                if visible {
                    shape.fill(color.opacity(opacity))
                        .shadow(color: .black.opacity(raised ? (dark ? 0.25 : 0.06) : 0), radius: 2, y: 1)
                }
            }
            .overlay {
                if visible && contrast == .increased && level != .hover {
                    shape.stroke(.primary.opacity(0.5), lineWidth: 1).padding(0.5).allowsHitTesting(false)
                }
            }
    }
}

/// Native Liquid Glass on macOS 26+, regular material on older systems, and an
/// opaque fallback when glass is disabled or Reduce Transparency is enabled.
/// Reserved for floating functional-layer controls; never applied to content.
/// `interactive` opts the surface into pointer-tracking refraction (skipped under Reduce Motion).
struct LiquidGlass: ViewModifier {
    let kind: GlassShapeKind
    var overlay: Color? = nil
    var interactive = false
    var fallbackColor: Color
    var materialFallback = true

    @AppStorage("appearance.glass") private var glass = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = GlassShape(kind: kind)
        if !glass || reduceTransparency {
            return AnyView(content.background(fallbackColor, in: shape).overlay(overlayView(overlay, in: shape)))
        }
        if #available(macOS 26.0, *) {
            return AnyView(content
                .glassEffect(.regular.interactive(interactive && !reduceMotion), in: shape)
                .overlay(overlayView(overlay, in: shape)))
        }
        if materialFallback {
            return AnyView(content.background(.regularMaterial, in: shape).overlay(overlayView(overlay, in: shape)))
        }
        return AnyView(content.background(fallbackColor, in: shape).overlay(overlayView(overlay, in: shape)))
    }

    @ViewBuilder
    private func overlayView(_ overlay: Color?, in shape: GlassShape) -> some View {
        if let overlay {
            shape.fill(overlay).allowsHitTesting(false)
        }
    }
}

/// Frosted shell backdrop: the standard behind-window sidebar material (the Finder-sidebar
/// look), which blurs the desktop and lets its color through, and dims automatically when
/// the window is inactive. A theme wash on top is drawn by SwiftUI. Requires a non-opaque
/// window (see `WindowTransparency`).
struct ShellBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .sidebar
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Makes the hosting window non-opaque so the shell backdrop can reveal the desktop.
/// Reverts to an opaque window when transparency is disabled.
struct WindowTransparency: NSViewRepresentable {
    var enabled: Bool
    func makeNSView(context: Context) -> TransparencyView { TransparencyView() }
    func updateNSView(_ view: TransparencyView, context: Context) {
        view.enabled = enabled
        view.apply()
    }
    final class TransparencyView: NSView {
        var enabled = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            guard let window else { return }
            if window.isOpaque == enabled { window.isOpaque = !enabled }
            let background: NSColor = enabled ? .clear : .windowBackgroundColor
            if window.backgroundColor != background { window.backgroundColor = background }
            window.invalidateShadow()
        }
    }
}

/// Browser-style tab outline: rounded top corners and outward-flaring bottom feet, so
/// the selected tab merges into the content card below (as in the reference designs).
struct BrowserTabShape: Shape {
    var radius: CGFloat = 10
    var foot: CGFloat = 8
    /// False when the tab sits flush with the card's leading edge (the card corner is squared).
    var leadingFoot = true
    /// Open outline (no bottom edge), for stroking under Increase Contrast.
    var open = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, rect.height / 2), f = min(foot, rect.height / 2)
        if leadingFoot {
            path.move(to: CGPoint(x: rect.minX - f, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - f), control: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - f))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + f, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        if !open { path.closeSubpath() }
        return path
    }
}

/// Tab surfaces. `.browser`: the selected tab is filled with the card color and joins the
/// content card below (reference design); other tabs are plain text on the shell with a hover
/// wash and hairline separators. `.inset`: segmented-style tabs inside a card (terminal).
/// No per-tab glass (glass on glass).
struct WorkspaceTabSurface: ViewModifier {
    enum Style { case browser, inset }
    let selected: Bool
    /// Fill of the card a browser tab joins.
    var cardColor: Color = .clear
    var style: Style = .browser
    /// Trailing hairline separator (browser style, unselected tabs).
    var showsSeparator = false
    /// The tab starts at the card's leading edge, so it has no leading foot.
    var flushLeading = false
    @State private var hovering = false
    @AppStorage("editor.theme") private var theme = "System"
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let palette = ThemeStore.shared.theme(named: theme).palette(dark: colorScheme == .dark)
        content
            .foregroundStyle(Color(nsColor: ThemePalette.color(palette.text)).opacity(selected ? 1 : 0.62))
            .background { surface }
            .overlay(alignment: .trailing) {
                if style == .browser && !selected && showsSeparator && !hovering {
                    Rectangle().fill(.primary.opacity(colorScheme == .dark ? 0.14 : 0.12)).frame(width: 1, height: 14)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 }
    }

    @ViewBuilder private var surface: some View {
        let dark = colorScheme == .dark
        switch style {
        case .browser:
            if selected {
                BrowserTabShape(leadingFoot: !flushLeading)
                    .fill(cardColor)
                    // Same shadow as the card, masked off below the tab's bottom edge so it
                    // never falls onto the card and shows a seam.
                    .cardShadow(dark: dark)
                    .mask(Rectangle().padding([.top, .horizontal], -60))
                    // Extend 1pt to cover the card's top hairline so tab and card read as one.
                    // Must come after the mask, or the mask clips this overlap away.
                    .padding(.bottom, -1)
                    .overlay {
                        // Open outline (no bottom edge) matches the card border, so no seam at the join.
                        // Inset 0.5pt so the hairline sits inside the edge like the card's strokeBorder.
                        BrowserTabShape(leadingFoot: !flushLeading, open: true)
                            .stroke(.primary.opacity(WorkspacePaneSurface.borderOpacity(dark: dark, increasedContrast: contrast == .increased)), lineWidth: 1)
                            .padding([.top, .horizontal], 0.5)
                            .padding(.bottom, -0.5)
                    }
            } else if hovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(ShellFill.opacity(.hover, dark: dark)))
                    .padding(.vertical, 3)
            }
        case .inset:
            if selected || hovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.primary.opacity(selected ? (dark ? 0.1 : 0.06) : 0.035))
                    .overlay {
                        if selected && contrast == .increased {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                        }
                    }
            }
        }
    }
}

/// App-wide light/dark choice. System follows macOS; Light and Dark override it for every
/// window, AppKit views included (editor, terminal, materials).
enum AppearanceMode: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor static func apply(_ raw: String) {
        NSApp.appearance = (AppearanceMode(rawValue: raw) ?? .system).nsAppearance
    }
}

/// Content card: opaque theme background, continuous rounded corners, hairline border and a
/// layered shadow (tight contact shadow + wide ambient shadow) so editor, preview and terminal
/// float clearly above the translucent shell.
struct WorkspacePaneSurface: ViewModifier {
    var fill: Color
    /// Square the top-leading corner where the selected tab joins the card.
    var joinsTab = false
    var hidesTopBorder = false
    static var radius: CGFloat { ShellAppearance.cardRadius }
    /// Hairline opacity shared by the card and the selected tab that joins it.
    static func borderOpacity(dark: Bool, increasedContrast: Bool) -> Double {
        increasedContrast ? 0.4 : (dark ? 0.09 : 0.05)
    }
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let r = Self.radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: joinsTab ? 0 : r, bottomLeadingRadius: r,
                                           bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
        let dark = colorScheme == .dark
        // Keep scrolling image, text and web content out of the card’s border pixel.
        content.padding(1).clipShape(shape)
            .background {
                // Shadows live on a SwiftUI shape: AppKit-hosted content (editor, terminal)
                // is not part of SwiftUI's render tree and would not cast one.
                shape.fill(fill).cardShadow(dark: dark)
            }
            .overlay(alignment: .top) {
                if hidesTopBorder { fill.frame(height: 2) }
            }
            .overlay {
                shape.strokeBorder(.primary.opacity(Self.borderOpacity(dark: dark, increasedContrast: contrast == .increased)), lineWidth: 1)
                    .mask {
                        if hidesTopBorder {
                            VStack(spacing: 0) { Color.clear.frame(height: 2); Rectangle() }
                        } else {
                            Rectangle()
                        }
                    }
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Layered card shadow (tight contact + wide ambient), shared by content cards and the selected tab.
    func cardShadow(dark: Bool) -> some View {
        shadow(color: .black.opacity(dark ? 0.2 : 0.06), radius: 1.5, y: 1)
            .shadow(color: .black.opacity(dark ? 0.14 : 0.10), radius: dark ? 12 : 18, y: dark ? 5 : 8)
            .shadow(color: .black.opacity(dark ? 0 : 0.05), radius: 40, y: 18)
    }
}

/// Plain icon buttons with a soft hover/press wash. Glass is applied once to the
/// containing group (see `GlassControlGroup`) instead of to every button.
struct WorkspaceIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration)
    }

    private struct IconButtonBody: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label.font(.system(size: 12, weight: .medium))
                .frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
                .background(.primary.opacity(configuration.isPressed ? 0.14 : (hovering && isEnabled ? 0.07 : 0)),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering = $0 }
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// Pill-shaped top-right action, like the reference "Ask AI" button: a soft white/light wash
/// on the shell with icon and label. Selected (pane visible) gets a stronger wash and the accent
/// icon tint. No glass, matching the references.
struct ShellPillButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, selected: selected)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let dark = colorScheme == .dark
            let level: ShellFill.Level = selected || configuration.isPressed ? .selected : .field
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(height: 28)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(dark ? 0.8 : 0.72)))
                .modifier(ShellFill(level: level, kind: .roundedRect(8),
                                    visible: selected || hovering || configuration.isPressed, raised: selected))
                .overlay {
                    if contrast == .increased {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.primary.opacity(0.4), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hovering = $0 }
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

struct ThemePalette: Equatable {
    /// Single background source for the editor, terminal and every preview (native and web).
    let editor: String
    let text: String
    let accent: String
    let surface: String

    var preview: String { editor }

    static func color(_ hex: String) -> NSColor {
        let value = UInt32(hex, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    func web(font: String, size: Double, dark: Bool) -> [String: Any] {
        ["background": "#" + editor, "foreground": "#" + text,
         "accent": "#" + accent, "surface": "#" + surface,
         "font": font == "System Monospaced" ? "ui-monospace" : font,
         "size": min(32, max(10, size)), "dark": dark]
    }
}
