import AppKit
import SwiftUI

enum WorkspaceLayout: String, CaseIterable, Identifiable {
    case columns, dual

    var id: Self { self }
    var title: String {
        switch self {
        case .columns: "三栏"
        case .dual: "并排"
        }
    }

    var symbol: String {
        switch self {
        case .columns: "sidebar.left"
        case .dual: "rectangle.split.2x1"
        }
    }
}

enum WorkspaceTheme: String, CaseIterable, Identifiable {
    case native, paper, graphite, comic, pixel, geometry, collage, blueprint, deco

    var id: Self { self }
    var title: String {
        switch self {
        case .native: "系统玻璃"
        case .paper: "暖纸"
        case .graphite: "石墨"
        case .comic: "漫画分镜"
        case .pixel: "像素终端"
        case .geometry: "几何色块"
        case .collage: "剪贴拼贴"
        case .blueprint: "工程蓝图"
        case .deco: "装饰艺术"
        }
    }

    var appearanceName: NSAppearance.Name? {
        switch self {
        case .native: nil
        case .graphite, .pixel, .blueprint, .deco: .darkAqua
        default: .aqua
        }
    }

    struct Palette {
        let canvas, surface, rail, control, ink, muted, line, accent, selection, onAccent, thumb, thumbHover: NSColor

        init(_ canvas: UInt32, _ surface: UInt32, _ rail: UInt32, _ control: UInt32, _ ink: UInt32,
             _ muted: UInt32, _ line: UInt32, _ accent: UInt32, _ selection: UInt32, _ onAccent: UInt32,
             _ thumb: UInt32, _ thumbHover: UInt32) {
            self.canvas = Self.color(canvas)
            self.surface = Self.color(surface)
            self.rail = Self.color(rail)
            self.control = Self.color(control)
            self.ink = Self.color(ink)
            self.muted = Self.color(muted)
            self.line = Self.color(line)
            self.accent = Self.color(accent)
            self.selection = Self.color(selection)
            self.onAccent = Self.color(onAccent)
            self.thumb = Self.color(thumb)
            self.thumbHover = Self.color(thumbHover)
        }

        static func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    /// Fixed palettes use the same semantic roles and sRGB colors as the HTML design.
    var palette: Palette? {
        switch self {
        case .native: nil
        case .paper: .init(0xfffbf1, 0xf8f0df, 0xede5d1, 0xf2ead7, 0x2c332a, 0x535d4a, 0xdbd0b9, 0x365b43, 0xdce8d2, 0xffffff, 0x75795e, 0x4e6249)
        case .graphite: .init(0x1b202a, 0x222835, 0x181d26, 0x2b3342, 0xf2f4fa, 0xb6bece, 0x3c4658, 0xb6c6ff, 0x333f61, 0x161e34, 0x8491ab, 0xa3b7e0)
        case .comic: .init(0xfffdf3, 0xf6eddb, 0xf4ecd9, 0xfff4cb, 0x221e25, 0x514846, 0x756259, 0xa32232, 0xffde70, 0xffffff, 0x776055, 0xa32232)
        case .pixel: .init(0x211c36, 0x2c2545, 0x19162a, 0x3b3059, 0xfcf4ff, 0xcbbfe1, 0x7a6b96, 0xa1edcc, 0x31494d, 0x182b28, 0x9d8ec4, 0xbff6df)
        case .geometry: .init(0xfffefa, 0xf3f0e6, 0xf5d561, 0xebe8db, 0x191b26, 0x47443c, 0x797568, 0x2543bd, 0xdfebff, 0xffffff, 0x525981, 0x2543bd)
        case .collage: .init(0xfff9ea, 0xf0e8d6, 0xe9d9bc, 0xfaeed2, 0x292626, 0x554e45, 0x8b7769, 0x315b51, 0xd7e7d9, 0xffffff, 0x7a6254, 0x315b51)
        case .blueprint: .init(0x183655, 0x1e4265, 0x15324f, 0x284f73, 0xf3f8fe, 0xc1d7ed, 0x6d91b3, 0xffd0a1, 0x325575, 0x2a261f, 0xa0bdde, 0xffd0a1)
        case .deco: .init(0x1c2825, 0x263631, 0x18231f, 0x34443a, 0xfbf0d8, 0xd2c3a7, 0x9c8a5c, 0xe4c87e, 0x404232, 0x282318, 0xb6a272, 0xedd393)
        }
    }

    var canvas: Color { Color(nsColor: palette?.canvas ?? .textBackgroundColor) }
    var surface: Color { Color(nsColor: palette?.surface ?? .windowBackgroundColor) }
    var rail: Color { Color(nsColor: palette?.rail ?? .windowBackgroundColor) }
    var ink: Color { Color(nsColor: palette?.ink ?? .labelColor) }
    var muted: Color { Color(nsColor: palette?.muted ?? .secondaryLabelColor) }
    var accent: Color { palette.map { Color(nsColor: $0.accent) } ?? .accentColor }
    var selection: Color { palette.map { Color(nsColor: $0.selection) } ?? .accentColor.opacity(0.16) }
    var line: Color { Color(nsColor: palette?.line ?? .separatorColor) }
    var chrome: Color {
        switch self {
        case .comic: Color(nsColor: Palette.color(0xffda56))
        case .geometry: accent
        case .paper, .collage: canvas
        case .pixel, .blueprint, .deco, .graphite: rail
        case .native: surface
        }
    }
    var chromeInk: Color { self == .geometry ? .white : self == .deco ? accent : ink }
    var buttonRadius: CGFloat {
        switch self {
        case .native: 10
        case .graphite: 4
        case .comic, .geometry, .pixel: 0
        default: 2
        }
    }
    var panelRadius: CGFloat { self == .native ? QuickPanel.cornerRadius : buttonRadius * 2 }
    var scrollRadius: CGFloat {
        switch self {
        case .comic, .pixel, .blueprint: 0
        case .paper, .geometry: 1
        case .deco, .collage: 2
        case .native, .graphite: 4
        }
    }
    var rowPadding: CGFloat { self == .pixel || self == .graphite ? 4 : self == .native ? 6 : 8 }
    var hasHardShadow: Bool { self == .comic || self == .pixel || self == .collage }

    func titleFont(_ size: CGFloat) -> Font {
        switch self {
        case .paper, .collage, .deco: .system(size: size, weight: .semibold, design: .serif)
        case .pixel, .blueprint: .system(size: size, weight: .semibold, design: .monospaced)
        case .comic, .geometry: .system(size: size, weight: .black)
        default: .system(size: size, weight: .semibold)
        }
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

struct WorkspaceControlStyle: ButtonStyle {
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.buttonRadius)
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color(nsColor: .systemRed) : theme.ink)
            .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 30)
            .background {
                if let palette = theme.palette {
                    shape.fill(Color(nsColor: configuration.isPressed || hovered ? palette.selection : palette.canvas))
                    shape.strokeBorder(theme.line, style: StrokeStyle(lineWidth: theme == .deco ? 2 : 1, dash: theme == .blueprint ? [3, 2] : []))
                    if theme.hasHardShadow && !configuration.isPressed {
                        shape.strokeBorder(theme.line.opacity(0.85), lineWidth: 1).offset(x: 1.5, y: 1.5)
                    }
                } else {
                    shape.fill(Color.primary.opacity(configuration.isPressed ? 0.13 : hovered ? 0.08 : 0))
                }
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.48)
            .onHover { hovered = $0 }
    }
}

struct WorkspaceDivider: View {
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        Rectangle().fill(theme.line)
            .frame(height: theme == .comic || theme == .deco ? 2 : 1)
            .accessibilityHidden(true)
    }
}

/// 快捷面板和后续原生窗口共用的语义样式。系统主题跟随宿主外观。
struct WorkspacePanelStyle {
    let theme: WorkspaceTheme
    let scheme: ColorScheme
    let reduceTransparency: Bool
    private var lightGlass: Bool { theme == .native && scheme == .light }
    var ink: Color { lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0x242830)) : theme.ink }
    var accent: Color { lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0x344a93)) : theme.accent }
    var muted: Color { lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0x525b6b)) : theme.muted }
    var line: Color { lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0xd6dbe7)) : theme.line }
    var control: Color {
        if let palette = theme.palette { return Color(nsColor: palette.control) }
        return lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0xeff1f8)) : theme.surface
    }
    var canvas: Color { lightGlass ? Color(nsColor: WorkspaceTheme.Palette.color(0xf6f8ff)) : theme.canvas }
    var glass: Color {
        switch theme {
        case .graphite: theme.canvas
        case .pixel: Color(nsColor: WorkspaceTheme.Palette.color(0x28223d))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0x1c3a5a))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0x22302b))
        case .native: canvas.opacity(reduceTransparency ? 1 : 0.90)
        default: canvas
        }
    }
    var chrome: Color { lightGlass ? Color(white: 0.98) : theme.chrome }
    var edge: CGFloat {
        switch theme {
        case .comic, .pixel, .geometry: 2
        case .deco: 3
        default: 1
        }
    }

    // 列表首行位置、行高与行距来自产品在 466 × 590 下的布局。
    var metrics: (top: CGFloat, height: CGFloat, gap: CGFloat) {
        switch theme {
        case .native: (146, 51, 4)
        case .paper: (143, 50, 0)
        case .graphite: (141, 45, 4)
        case .comic: (149, 51, 6)
        case .pixel: (148, 45, 4)
        case .geometry: (146, 50, 0)
        case .collage: (147, 50, 6)
        case .blueprint: (144, 51, 0)
        case .deco: (150, 51, 4)
        }
    }

    var separator: Color { [.comic, .geometry].contains(theme) ? ink : line }
    var titleFont: Font { .system(size: 12, weight: .semibold, design: fontDesign) }
    var captionFont: Font { .system(size: 10, design: fontDesign) }
    private var fontDesign: Font.Design { [.pixel, .blueprint].contains(theme) ? .monospaced : .default }
    var searchFill: Color { lightGlass ? .white.opacity(reduceTransparency ? 1 : 0.72) : canvas }
    var toolFill: Color { lightGlass || [.geometry, .comic].contains(theme) ? .white : chrome }
}
