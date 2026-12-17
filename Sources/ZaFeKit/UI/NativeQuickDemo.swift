import SwiftUI

struct SpikeDemo: View {
    static func records(_ count: Int) throws -> [LibraryRecord] {
        let titles = ["周五设计评审", "swift test --no-parallel", "城市散步路线", "ZaFe 快捷面板",
                      "项目周报 · 第 12 期", "Coffee & Books", "待办清单", "周末书单"]
        let bodies = ["确认交互稿，整理大家的反馈", "串行执行测试", "从美术馆出发，沿河走到旧书店",
                      "核对浅色和深色主题下的文字可读性", "本周进展与下一步计划", "周六上午十点见", "整理照片，备份资料", "设计中的设计"]
        let date = Calendar.current.startOfDay(for: .now)
        return try (0..<count).map { index in
            let i = index % titles.count
            let record = try LibraryRecord(kind: i.isMultiple(of: 2) ? .note : .text, isClipboard: !i.isMultiple(of: 2),
                title: titles[i], body: bodies[i], now: date.addingTimeInterval(Double(54000 - i * 780)))
            record.isFavorite = i == 0 || i == 5
            return record
        }
    }

    let rows: [LibraryRecord]
    @State private var query = ""
    @State private var index = 0

    var body: some View {
        let theme = WorkspaceTheme.allCases[index]
        SpikePanel(theme: theme, rows: rows.filter { $0.matches(query, filter: .all) }, query: $query)
            .overlay(alignment: .topLeading) {
                Button { index = (index + 1) % WorkspaceTheme.allCases.count } label: {
                    Color.clear.frame(width: 110, height: 50).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("切换主题，当前为" + theme.title)
            }
    }
}

/// 只用于固定尺寸的列表验证，工具栏图标不连接真实命令。
struct SpikePanel: View {
    let theme: WorkspaceTheme
    let rows: [LibraryRecord]
    @Binding var query: String
    @State private var filter = LibraryFilter.all
    @State private var hover: UUID?
    @State private var copyHover: UUID?

    private var visible: [LibraryRecord] {
        filter == .all ? rows : rows.filter { $0.matches("", filter: filter) }
    }

    private var ink: Color { theme == .native ? Color(nsColor: WorkspaceTheme.Palette.color(0x242830)) : theme.ink }
    private var accent: Color { theme == .native ? Color(nsColor: WorkspaceTheme.Palette.color(0x344a93)) : theme.accent }
    private var muted: Color { theme == .native ? Color(nsColor: WorkspaceTheme.Palette.color(0x525b6b)) : theme.muted }
    private var line: Color { theme == .native ? Color(nsColor: WorkspaceTheme.Palette.color(0xd6dbe7)) : theme.line }
    private var control: Color { theme.palette.map { Color(nsColor: $0.control) } ?? Color(nsColor: WorkspaceTheme.Palette.color(0xeff1f8)) }
    private var canvas: Color { theme == .native ? Color(nsColor: WorkspaceTheme.Palette.color(0xf6f8ff)) : theme.canvas }
    private var glass: Color {
        switch theme {
        case .graphite: theme.canvas
        case .pixel: Color(nsColor: WorkspaceTheme.Palette.color(0x28223d))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0x1c3a5a))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0x22302b))
        case .native: canvas.opacity(0.90)
        default: canvas
        }
    }
    private var chrome: Color { theme == .native ? Color(white: 0.98) : theme.chrome }
    private var edge: CGFloat {
        switch theme {
        case .comic, .pixel, .geometry: 2
        case .deco: 3
        default: 1
        }
    }

    // 列表首行位置、行高与行距来自产品在 466 × 590 下的布局。
    private var metrics: (top: CGFloat, height: CGFloat, gap: CGFloat) {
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

    private var header: some View {
        HStack(spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: "bolt")
                Text("快捷面板").bold()
            }
            .padding(.horizontal, theme == .collage ? 10 : 0)
            .padding(.vertical, 4)
            .background(theme == .collage ? Color(nsColor: WorkspaceTheme.Palette.color(0xdbc2ed)) : .clear)
            .rotationEffect(.degrees(theme == .collage ? -2 : 0))
            Spacer()
            ForEach(["slider.horizontal.3", "pin", "rectangle.split.3x1"], id: \.self) { name in
                let shape = RoundedRectangle(cornerRadius: [.native, .geometry].contains(theme) ? 17 : theme.buttonRadius)
                Image(systemName: name).frame(width: 34, height: 34)
                    .foregroundStyle(theme == .geometry ? ink : theme.chromeInk)
                    .background([.native, .geometry, .comic].contains(theme) ? Color.white : chrome, in: shape)
                    .overlay(shape.strokeBorder(theme == .comic ? ink : line))
                    .shadow(color: .black.opacity(theme == .comic ? 1 : 0.12), radius: theme == .native ? 2 : 0, x: theme == .comic ? 2 : 0, y: 1)
            }
        }
        .foregroundStyle(theme == .native ? ink : theme.chromeInk)
        .padding(.horizontal, 13).frame(height: 52 + edge).background(chrome)
        .overlay(alignment: .bottom) { separator.frame(height: edge) }
    }

    private var separator: Color { [.comic, .geometry].contains(theme) ? ink : line }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                TextField("搜索全部记录", text: $query).textFieldStyle(.plain).foregroundStyle(ink)
                Spacer()
            }
            .foregroundStyle(muted).padding(.horizontal, 9)
            .frame(height: theme == .graphite ? 31 : theme == .paper ? 35 : 36)
            .background(theme == .native ? Color.white.opacity(0.72) : canvas, in: RoundedRectangle(cornerRadius: theme == .native ? 18 : theme.buttonRadius))
            .overlay {
                if theme == .paper {
                    muted.frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
                } else {
                    RoundedRectangle(cornerRadius: theme == .native ? 18 : theme.buttonRadius)
                        .strokeBorder(separator, style: StrokeStyle(lineWidth: 1, dash: [.blueprint, .collage].contains(theme) ? [3, 3] : []))
                }
            }
            HStack(spacing: 4) {
                ForEach(LibraryFilter.allCases.filter { $0 != .trash }) { tab in
                    if tab == .favorites { line.frame(width: 1, height: 20).padding(.horizontal, 3) }
                    Button { filter = tab } label: {
                        HStack(spacing: 3) {
                            if tab == .favorites { Image(systemName: "star") }
                            Text(tab.label)
                        }
                        .font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).frame(height: 27)
                        .foregroundStyle(tab == filter ? accent : ink)
                        .background(tab == filter ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: min(5, theme.buttonRadius)))
                        .overlay { if tab == filter && theme == .comic { Rectangle().fill(chrome).border(ink).overlay(Text(tab.label).font(.system(size: 11, weight: .bold))) } }
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 11)
    }

    private func mark(_ note: Bool) -> some View {
        let size: CGFloat = theme == .graphite ? 28 : 33
        let shape = RoundedRectangle(cornerRadius: theme == .native ? 11 : theme.buttonRadius)
        return ZStack {
            switch theme {
            case .geometry:
                if note { Circle().fill(accent) }
                else { Path { p in p.addLines([CGPoint(x: 16, y: 0), CGPoint(x: 33, y: 33), CGPoint(x: 0, y: 33)]) }.fill(Color.yellow) }
            case .collage:
                Rectangle().fill(note ? Color(nsColor: WorkspaceTheme.Palette.color(0xefd177)) : Color(nsColor: WorkspaceTheme.Palette.color(0xdbc2ed)))
            case .paper: Color.clear
            case .deco:
                UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
                    .fill(theme.rail).strokeBorder(line, lineWidth: 2)
            default:
                shape.fill([.pixel, .graphite].contains(theme) ? theme.rail : theme == .comic ? canvas : control)
                    .strokeBorder(separator, style: StrokeStyle(lineWidth: 1, dash: theme == .blueprint ? [3, 3] : []))
            }
            if theme == .pixel { Text(note ? "▣" : "T").bold() }
            else {
                // web/scripts/core.js 的 note 和 text 路径，按 17pt 图标缩放。
                Path { p in
                    if note {
                        p.addLines([CGPoint(x: 3.5, y: 3), CGPoint(x: 3.5, y: 14), CGPoint(x: 11.5, y: 14),
                                    CGPoint(x: 13.5, y: 12), CGPoint(x: 13.5, y: 3)])
                        p.closeSubpath()
                    }
                    for i in 0..<(note ? 3 : 4) {
                        let y = CGFloat(i * 4 + (note ? 8 : 6)) * 17 / 24
                        p.move(to: CGPoint(x: note ? 5.7 : 3, y: y))
                        p.addLine(to: CGPoint(x: note ? (i == 2 ? 9 : 11.3) : (i == 3 ? 11 : 14), y: y))
                    }
                }.stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)).frame(width: 17, height: 17)
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(theme == .geometry && note ? .white : [.geometry, .comic, .collage].contains(theme) ? ink : accent)
        .rotationEffect(.degrees(theme == .comic ? -4 : theme == .collage ? (note ? -5 : 5) : 0))
    }

    private func row(_ record: LibraryRecord) -> some View {
        HStack(spacing: 8) {
            mark(record.kind == .note)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.displayTitle).font(.system(size: 12, weight: .semibold)).frame(height: 18)
                Text(record.subtitle).font(.system(size: 10)).foregroundStyle(muted).frame(height: 15)
            }.lineLimit(1)
            Spacer(minLength: 0)
            if record.isFavorite { Text("★").foregroundStyle(accent) }
            Group {
                if copyHover == record.id { Image(systemName: "doc.on.doc") }
                else { Text(WebLibraryTime.string(for: record.touchedAt)).font(.system(size: 10, design: .monospaced)) }
            }
            .foregroundStyle(muted).frame(width: 32, height: 30)
            .onHover { copyHover = $0 ? record.id : nil }
        }
        .padding(.horizontal, metrics.height == 50 ? 7 : 8)
        .frame(height: metrics.height)
        .background(hover == record.id ? theme.selection : theme == .graphite ? theme.surface : .clear)
        .overlay {
            switch theme {
            case .comic, .pixel, .graphite: RoundedRectangle(cornerRadius: theme.buttonRadius).strokeBorder(separator)
            case .native: EmptyView()
            default:
                Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 460, y: 0)) }
                    .stroke(line, style: StrokeStyle(lineWidth: 1, dash: [.collage, .blueprint].contains(theme) ? [3, 3] : []))
                    .frame(height: 1).clipped().frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .contentShape(Rectangle()).onHover { hover = $0 ? record.id : nil }
    }

    var body: some View {
        let items = visible
        VStack(spacing: 0) {
            VStack(spacing: 0) { header; controls }
                .frame(height: metrics.top - edge, alignment: .top)
            ScrollView {
                LazyVStack(spacing: metrics.gap) {
                    ForEach(items, id: \.id) { record in row(record) }
                }.padding(.leading, 7).padding(.trailing, items.count > 7 && theme != .graphite ? 16 : 7)
            }
            HStack(spacing: 27) {
                Text("\(query.isEmpty ? "" : "找到 ")\(items.count) 项").font(.system(size: 11)).foregroundStyle(muted)
                Spacer()
                Image(systemName: "plus")
                Image(systemName: "note.text")
                Image(systemName: "gearshape")
            }
            .padding(.leading, 13).padding(.trailing, 22).frame(height: 45)
            .background(theme == .native ? chrome : theme.surface)
            .overlay(alignment: .top) { separator.frame(height: 1) }
        }
        .font(.system(size: 13)).foregroundStyle(ink)
        .padding(edge).background(glass)
        .overlay(RoundedRectangle(cornerRadius: theme == .native ? 18 : 2).strokeBorder(separator, lineWidth: edge))
        .clipShape(RoundedRectangle(cornerRadius: theme == .native ? 18 : 2))
        .frame(width: 466, height: 590)
        .environment(\.colorScheme, theme.appearanceName == .darkAqua ? .dark : .light)
    }
}

#if NATIVE_QUICK_SPIKE
@MainActor
public final class NativeQuickDemoDelegate: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 466, height: 590),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        menu.addItem(withTitle: "ZaFe-Native", action: nil, keyEquivalent: "").submenu = appMenu
        for count in [8, 1000, 10000] {
            let item = appMenu.addItem(withTitle: "载入 \(count) 条模拟记录", action: #selector(changeSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = count
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 ZaFe-Native", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = menu
        window.isReleasedWhenClosed = false
        load(8)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func changeSize(_ sender: NSMenuItem) { load(sender.tag) }

    private func load(_ count: Int) {
        do {
            window.title = "原生样板 · 点击「快捷面板」切换主题 · \(count) 条"
            window.contentView = NSHostingView(rootView: SpikeDemo(rows: try SpikeDemo.records(count)))
        } catch {
            NSApp.presentError(error)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
