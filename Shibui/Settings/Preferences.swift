import AppKit
import SwiftUI

enum StartupContent: String, CaseIterable {
case welcome = "Welcome"
case untitled = "Untitled file"
case terminal = "Terminal"
case restore = "Last session"
}

struct PreferencesView: View {
    @AppStorage("appearance.glass") private var glass = true
@AppStorage("startup.content") private var startupContent = StartupContent.welcome.rawValue
    @AppStorage("appearance.shellTint") private var tint = ShellAppearance.defaultTint
    @AppStorage("appearance.mode") private var mode = AppearanceMode.system.rawValue
    @AppStorage("editor.theme") private var theme = "System"
    @AppStorage("editor.font") private var font = "System Monospaced"
    @AppStorage("editor.size") private var size = 14.0
    @AppStorage("editor.tabWidth") private var tabWidth = 4
    @AppStorage("editor.wrap") private var wrap = true
@AppStorage("terminal.inactivePaneDim") private var inactivePaneDim = true
    @AppStorage(TerminalWorkspaceModel.attentionSoundKey) private var attentionSound = true
    @AppStorage(WorkspacePlacement.key) private var workspacePlacement = WorkspacePlacement.sidebar.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let themes = ThemeStore.shared

    var body: some View {
        TabView {
            Form {
                Picker("When opening a new window", selection: $startupContent) {
                    ForEach(StartupContent.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("Appearance", selection: $mode) {
                    ForEach(AppearanceMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Picker("Workspaces", selection: $workspacePlacement) {
                    ForEach(WorkspacePlacement.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Toggle("Translucent window", isOn: $glass)
Toggle("Dim inactive terminal panes", isOn: $inactivePaneDim)
                Toggle("Play a sound when a terminal needs attention", isOn: $attentionSound)
                LabeledContent("Theme tint") {
                    HStack(spacing: 8) {
                        Image(systemName: "circle.dotted").help("Desktop color")
                        Slider(value: $tint, in: ShellAppearance.tintRange)
                            .accessibilityLabel("Sidebar theme tint")
                            .accessibilityValue("\(Int(tint * 100)) percent")
                        Image(systemName: "circle.fill").help("Theme color")
                    }.foregroundStyle(.secondary)
                }.disabled(!glass || reduceTransparency)
                Text("Appearance switches the whole app between light and dark, or follows macOS. The sidebar and tab bar are frosted, so your desktop's color shows through; Theme tint blends in the color theme. Code, preview and terminal stay on solid cards so text keeps full contrast. Reduce Transparency makes the whole window solid.")
                    .font(.caption).foregroundStyle(.secondary)
            }.tabItem { Label("Appearance", systemImage: "circle.lefthalf.filled") }
            Form {
                // A missing stored theme shows as System, the theme actually in use.
                Picker("Color theme", selection: Binding(get: { themes.theme(named: theme).name }, set: { theme = $0 })) {
                    ForEach(themes.themes, id: \.name) { Text($0.name).tag($0.name) }
                }
                Text("Applies to syntax, editor and preview backgrounds, Markdown and Mermaid. Colors adapt to light and dark appearance.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Open Themes Folder") {
                        try? themes.exportBundledIfEmpty()
                        NSWorkspace.shared.open(themes.user)
                    }
                    Button("Reload Themes") { themes.reload() }
                }
                ForEach(themes.errors, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            }.tabItem { Label("Theme", systemImage: "paintpalette") }
            Form {
                Picker("Font family", selection: $font) {
                    Text("System Monospaced").tag("System Monospaced")
                    ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) { Text($0).tag($0) }
                }
                Slider(value: $size, in: 10...32, step: 1) { Text("Size: \(Int(size)) pt") }
                if font != "System Monospaced", NSFont(name: font, size: size) == nil {
                    Text("This font family cannot be resolved. System Monospaced is used until you select another font.").foregroundStyle(.orange)
                }
                Picker("Indentation", selection: $tabWidth) {
                    Text("2 spaces").tag(2)
                    Text("4 spaces").tag(4)
                    Text("8 spaces").tag(8)
                }
                Toggle("Wrap long lines", isOn: $wrap)
                Text("Font choices use installed fonts only. No font files are downloaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }.tabItem { Label("Editor", systemImage: "textformat") }
        }
        .formStyle(.grouped).padding(16).frame(width: 500, height: 370)
    }
}
