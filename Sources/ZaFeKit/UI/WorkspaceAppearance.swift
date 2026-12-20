import AppKit
import SwiftUI

enum WorkspaceTheme: String, CaseIterable, Identifiable {
    case native, light, dark

    var id: Self { self }
    var title: String {
        switch self {
        case .native: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    init(preference: String?) {
        switch preference {
        case "paper", "comic", "geometry", "collage", "light": self = .light
        case "graphite", "pixel", "blueprint", "deco", "dark": self = .dark
        default: self = .native
        }
    }

    var appearanceName: NSAppearance.Name? {
        switch self {
        case .native: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
        switch self {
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

    private static let palettes = Dictionary(uniqueKeysWithValues: allCases.map { mode in
        let ink = mode.color(0x292530, 0xf8f5fa)
        let base = mode.color(0xf8f6f8, 0x2b2832)
        let muted = mode.color(0x6d6677, 0xbbb4c6)
        let accent = mode.color(0x6945ad, 0xc8acff)
        return (mode, Palette(canvas: mode.color(0xfffefd, 0x25222b), surface: base,
                              rail: mode.color(0xeeeaf1, 0x211e27), control: base,
                              ink: ink, muted: muted, line: mode.color(0x292530, 0xeee7ff).withAlphaComponent(0.12),
                              accent: accent, selection: mode.color(0xeee9fc, 0x433859),
                              onAccent: mode.color(0xfffefd, 0x292530), thumb: muted, thumbHover: accent))
    })
    var palette: Palette? { Self.palettes[self] }
    var brand: Color { Color(nsColor: color(0x292530, 0xe3f678)) }
    var onBrand: Color { Color(nsColor: nsOnAccent) }
    var highlight: Color { Color(nsColor: color(0xe3f678, 0x292530)) }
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
