import AppKit
import SwiftUI

struct WorkspaceTheme: Hashable, CaseIterable {
    enum Mode: String, CaseIterable {
        case native, light, dark

        var title: String {
            switch self {
            case .native: "跟随系统"
            case .light: "浅色"
            case .dark: "深色"
            }
        }
    }

    enum Preset: String, CaseIterable {
        case violet, cobalt, teal, terracotta, berry

        var title: String {
            switch self {
            case .violet: "折光紫"
            case .cobalt: "钴蓝"
            case .teal: "松石绿"
            case .terracotta: "陶土橙"
            case .berry: "莓果红"
            }
        }

        struct Colors {
            let accent, selection, canvas, surface, rail, ink, muted: UInt32
        }

        var colors: (light: Colors, dark: Colors, detail: UInt32) {
            switch self {
            case .violet:
                (Colors(accent: 0x6945ad, selection: 0xeee9fc, canvas: 0xfffefd, surface: 0xf8f6f8,
                        rail: 0xeeeaf1, ink: 0x292530, muted: 0x6d6677),
                 Colors(accent: 0xc8acff, selection: 0x433859, canvas: 0x25222b, surface: 0x2b2832,
                        rail: 0x211e27, ink: 0xf8f5fa, muted: 0xbbb4c6),
                 0xe3f678)
            case .cobalt:
                (Colors(accent: 0x2453cf, selection: 0xe4ecff, canvas: 0xfcfcff, surface: 0xf3f6fc,
                        rail: 0xebf0f9, ink: 0x19243b, muted: 0x59667c),
                 Colors(accent: 0x91b6ff, selection: 0x233d68, canvas: 0x161f30, surface: 0x1d293e,
                        rail: 0x121a29, ink: 0xedf3ff, muted: 0xb0bfd9),
                 0xffb773)
            case .teal:
                (Colors(accent: 0x00746a, selection: 0xd9f3ec, canvas: 0xfafdfb, surface: 0xf0f7f4,
                        rail: 0xe5f0ec, ink: 0x18312e, muted: 0x506965),
                 Colors(accent: 0x6ee0c9, selection: 0x184942, canvas: 0x142623, surface: 0x1b302c,
                        rail: 0x101f1d, ink: 0xeaf9f5, muted: 0xafc9c2),
                 0xf2d281)
            case .terracotta:
                (Colors(accent: 0xaf4726, selection: 0xfbe6da, canvas: 0xfffaf4, surface: 0xfaf2e9,
                        rail: 0xf5ebe1, ink: 0x38251f, muted: 0x735f54),
                 Colors(accent: 0xffa57d, selection: 0x5a3326, canvas: 0x2d211d, surface: 0x382b25,
                        rail: 0x251b18, ink: 0xfff2e9, muted: 0xd4b9a9),
                 0xa8dad3)
            case .berry:
                (Colors(accent: 0xa52b53, selection: 0xfbe4ec, canvas: 0xfffbfa, surface: 0xfbf3f5,
                        rail: 0xf6eaef, ink: 0x36222b, muted: 0x715b65),
                 Colors(accent: 0xff95b5, selection: 0x59283d, canvas: 0x2c1d25, surface: 0x372630,
                        rail: 0x24181f, ink: 0xfff0f6, muted: 0xd6b7c6),
                 0xf5cb9d)
            }
        }
    }

    let mode: Mode
    let preset: Preset

    static let native = WorkspaceTheme(mode: .native)
    static let light = WorkspaceTheme(mode: .light)
    static let dark = WorkspaceTheme(mode: .dark)
    static let allCases = Preset.allCases.flatMap { preset in
        Mode.allCases.map { WorkspaceTheme(mode: $0, preset: preset) }
    }
    var rawValue: String { preset == .violet ? mode.rawValue : "\(mode.rawValue)-\(preset.rawValue)" }

    init(mode: Mode, preset: Preset = .violet) {
        self.mode = mode
        self.preset = preset
    }

    init(preference: String?, preset: String?) {
        switch preference {
        case "paper", "comic", "geometry", "collage", "light": mode = .light
        case "graphite", "pixel", "blueprint", "deco", "dark": mode = .dark
        default: mode = .native
        }
        self.preset = preset.flatMap(Preset.init(rawValue:)) ?? .violet
    }

    var appearanceName: NSAppearance.Name? {
        switch mode {
        case .native: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
        switch mode {
        case .light: return Palette.color(light)
        case .dark: return Palette.color(dark)
        case .native:
            return NSColor(name: nil) { appearance in
                Palette.color(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
            }
        }
    }

    struct Palette {
        let canvas, surface, rail, control, ink, muted, line, accent, selection, onAccent, thumb, thumbHover: NSColor

        static func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    private static let palettes = Dictionary(uniqueKeysWithValues: allCases.map { theme in
        let (light, dark, _) = theme.preset.colors
        let ink = theme.color(light.ink, dark.ink)
        let base = theme.color(light.surface, dark.surface)
        let muted = theme.color(light.muted, dark.muted)
        let accent = theme.color(light.accent, dark.accent)
        let line = theme.color(light.ink, theme.preset == .violet ? 0xeee7ff : dark.ink)
        return (theme, Palette(canvas: theme.color(light.canvas, dark.canvas), surface: base,
                               rail: theme.color(light.rail, dark.rail), control: base,
                               ink: ink, muted: muted, line: line.withAlphaComponent(0.12),
                               accent: accent, selection: theme.color(light.selection, dark.selection),
                               onAccent: theme.color(light.canvas, light.ink), thumb: muted, thumbHover: accent))
    })
    var palette: Palette? { Self.palettes[self] }
    var detail: Color { Color(nsColor: Palette.color(preset.colors.detail)) }
    var darkInk: Color { Color(nsColor: Palette.color(preset.colors.light.ink)) }
    var nsBrand: NSColor { color(preset.colors.light.ink, preset.colors.detail) }
    var brand: Color { Color(nsColor: nsBrand) }
    var onBrand: Color { Color(nsColor: nsOnAccent) }
    var highlight: Color { Color(nsColor: color(preset.colors.detail, preset.colors.light.ink)) }
    var canvas: Color { Color(nsColor: palette?.canvas ?? .textBackgroundColor) }
    var surface: Color { Color(nsColor: palette?.surface ?? .windowBackgroundColor) }
    var rail: Color { Color(nsColor: palette?.rail ?? .windowBackgroundColor) }
    var ink: Color { Color(nsColor: palette?.ink ?? .labelColor) }
    var muted: Color { Color(nsColor: palette?.muted ?? .secondaryLabelColor) }
    var accent: Color { palette.map { Color(nsColor: $0.accent) } ?? .accentColor }
    var selection: Color { palette.map { Color(nsColor: $0.selection) } ?? .accentColor.opacity(0.16) }
    var line: Color { Color(nsColor: palette?.line ?? .separatorColor) }
    var chrome: Color { canvas }
    var chromeInk: Color { ink }
    var buttonRadius: CGFloat { 9 }
    var panelRadius: CGFloat { 21 }
    var scrollRadius: CGFloat { 4 }

    func titleFont(_ size: CGFloat) -> Font { .custom("AvenirNext-DemiBold", size: size) }

    @MainActor func applyShell(to window: NSWindow, glass: Bool) {
        apply(to: window)
        window.isOpaque = !glass
        window.backgroundColor = glass ? .clear : palette?.rail ?? .windowBackgroundColor
    }

    @MainActor func apply(to window: NSWindow?, opaque: Bool = false) {
        guard let window else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            switch appearanceName {
            case .darkAqua: window.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
            case .aqua: window.appearance = NSAppearance(named: .accessibilityHighContrastAqua)
            default: window.appearance = nil
            }
        } else {
            window.appearance = appearanceName.flatMap(NSAppearance.init(named:))
        }
        if opaque { window.backgroundColor = palette?.canvas ?? .windowBackgroundColor }
    }
}

extension EnvironmentValues {
    @Entry var workspaceTheme: WorkspaceTheme = .native
}

extension View {
    func workspaceTheme(_ theme: WorkspaceTheme) -> some View {
        environment(\.workspaceTheme, theme)
            .tint(theme.accent)
    }
}

struct FoldShape: InsettableShape {
    var insetAmount: CGFloat = 0
    func inset(by amount: CGFloat) -> Self {
        var result = self
        result.insetAmount += amount
        return result
    }
    var radius: CGFloat = 10
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius,
                               bottomTrailingRadius: 3, topTrailingRadius: radius).path(in: rect.insetBy(dx: insetAmount, dy: insetAmount))
    }
}

extension NSWindow {
    /// Fold draws its shell under the title bar. The unified toolbar supplies
    /// native traffic-light insets without moving or replacing AppKit buttons.
    func configureFoldTitlebar() {
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        toolbarStyle = .unified
        toolbar = NSToolbar()
    }
}

struct FoldBrand: View {
    // The design reserves 16 + 23 + 4 + 12 points above the brand.
    static let topInset: CGFloat = 55
    static let image: NSImage = Bundle.module.url(forResource: "FoldBrand", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:)) ?? NSApp.applicationIconImage

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: Self.image).resizable().frame(width: 36, height: 36)
            Text("ZaFe").font(.custom("AvenirNext-Bold", size: 21)).tracking(-1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func foldShell(_ theme: WorkspaceTheme, glass: Bool) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: theme.panelRadius)
            if glass {
                shape.fill(theme.rail.opacity(0.68)).glassEffect(.regular, in: shape)
            } else {
                shape.fill(theme.rail)
            }
        }
    }
}

struct WorkspaceControlStyle: ButtonStyle {
    var primary = false
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(primary ? theme.onBrand : configuration.role == .destructive ? theme.dangerColor : theme.ink)
            .padding(.horizontal, primary ? 17 : 7).frame(minWidth: 32, minHeight: primary ? 38 : 32)
            .background(primary ? theme.brand : hovered || configuration.isPressed ? theme.selection : .clear, in: FoldShape())
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}

struct WorkspaceDivider: View {
    @Environment(\.workspaceTheme) private var theme
    var body: some View { Rectangle().fill(theme.line).frame(height: 1).accessibilityHidden(true) }
}

struct WorkspacePanelStyle {
    let theme: WorkspaceTheme
    let scheme: ColorScheme
    let reduceTransparency: Bool
    var ink: Color { theme.ink }
    var accent: Color { theme.accent }
    var muted: Color { theme.muted }
    var line: Color { theme.line }
    var control: Color { theme.surface }
    var canvas: Color { theme.canvas }
    var chrome: Color { canvas }
    var edge: CGFloat { 8 }
    var isQuickPanel = false
    var metrics: (top: CGFloat, height: CGFloat, gap: CGFloat) { (166, isQuickPanel ? 48 : 68, 3) }
    var separator: Color { line }
    var titleFont: Font { theme.titleFont(isQuickPanel ? 13 : 14) }
    var captionFont: Font { .system(size: 12) }
    var searchFill: Color { canvas }
}
