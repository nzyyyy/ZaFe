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
    var themeChanged: (WorkspaceTheme) -> Void = { _ in }
    @State private var index = 0

    var body: some View {
        let theme = WorkspaceTheme.allCases[index]
        SpikePanel(theme: theme, rows: rows.filter { $0.matches(query, filter: .all) }, query: $query)
            .overlay(alignment: .topLeading) {
                Button {
                    index = (index + 1) % WorkspaceTheme.allCases.count
                    themeChanged(WorkspaceTheme.allCases[index])
                } label: {
                    Color.clear.frame(width: 110, height: 50).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("切换主题，当前为" + theme.title)
            }
    }
}

/// 只用于隔离的列表验证，工具栏图标不连接真实命令。
struct SpikePanel: View {
    let theme: WorkspaceTheme
    let rows: [LibraryRecord]
    @Binding var query: String
    var fileSummaries: [UUID: String] = [:]
    @State private var filter = LibraryFilter.all
    @State private var hover: UUID?
    @State private var copyHover: UUID?

    private var visible: [LibraryRecord] {
        filter == .all ? rows : rows.filter { $0.matches("", filter: filter) }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency)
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
            Group {
                style.tool("slider.horizontal.3", label: "外观") {}
                style.tool("pin", label: "置顶") {}
                style.tool("rectangle.split.3x1", label: "内容库") {}
            }.disabled(true)
        }
        .foregroundStyle(theme == .native ? style.ink : theme.chromeInk)
        .padding(.horizontal, 13).frame(height: 52 + style.edge).background(style.chrome)
        .overlay(alignment: .bottom) { style.separator.frame(height: style.edge) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            style.search("搜索全部记录", query: $query)
            style.categories(LibraryFilter.allCases.filter { $0 != .trash }, selection: $filter)
        }
        .padding(.horizontal, 12).padding(.top, 11)
    }

    var body: some View {
        let items = visible
        VStack(spacing: 0) {
            VStack(spacing: 0) { header; controls }
                .frame(height: style.metrics.top - style.edge, alignment: .top)
            ScrollView {
                LazyVStack(spacing: style.metrics.gap) {
                    if items.isEmpty {
                        style.message(query.isEmpty ? "暂无记录" : "没有匹配的记录", symbol: "magnifyingglass")
                            .padding(.top, 28)
                    }
                    ForEach(items, id: \.id) { record in
                        let hit = record.kind == .image ? ImageOCRHit.make(record, query: query, selected: false, index: 0) : nil
                        style.recordRow(record, summary: fileSummaries[record.id] ?? record.subtitle, hit: hit,
                                        selected: false, hovered: hover == record.id,
                                        copyHovered: copyHover == record.id) { inside in
                            copyHover = inside ? record.id : nil
                        }.onHover { hover = $0 ? record.id : nil }
                    }
                }.padding(.leading, 7).padding(.trailing, items.count > 7 && theme != .graphite ? 16 : 7)
            }
            HStack(spacing: 27) {
                Text("\(query.isEmpty ? "" : "找到 ")\(items.count) 项").font(.system(size: 11)).foregroundStyle(style.muted)
                Spacer()
                Image(systemName: "plus")
                Image(systemName: "note.text")
                Image(systemName: "gearshape")
            }
            .padding(.leading, 13).padding(.trailing, 22).frame(height: 45)
            .background(theme == .native ? style.chrome : theme.surface)
            .overlay(alignment: .top) { style.separator.frame(height: 1) }
        }
        .font(.system(size: 13)).foregroundStyle(style.ink)
        .padding(style.edge).background(style.glass)
        .overlay(RoundedRectangle(cornerRadius: theme == .native ? 18 : 2).strokeBorder(style.separator, lineWidth: style.edge))
        .clipShape(RoundedRectangle(cornerRadius: theme == .native ? 18 : 2))
        .environment(\.colorScheme, theme.appearanceName == .darkAqua ? .dark : theme == .native ? scheme : .light)
    }
}

extension QuickPanel {
    func installBaseline(rows: [LibraryRecord]) {
        let host = PanelHostingView(rootView: SpikeDemo(rows: rows))
        host.sizingOptions = []
        host.rootView.themeChanged = { [weak host, weak self] theme in
            host?.themeProvider = { theme }
            host?.needsLayout = true
            self?.applyWorkspaceTheme(theme)
        }
        contentView = host
    }
}

#if NATIVE_QUICK_SPIKE || NATIVE_QUICK_BASELINE
@MainActor
public final class NativeQuickDemoDelegate: NSObject, NSApplicationDelegate {
    #if NATIVE_QUICK_BASELINE
    private let window = QuickPanel.makeWindow()
    #else
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 466, height: 590),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    #endif

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "ZaFe"
        menu.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = appMenu
        for count in [8, 1000, 10000] {
            let item = appMenu.addItem(withTitle: "载入 \(count) 条模拟记录", action: #selector(changeSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = count
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 " + name, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
            let rows = try SpikeDemo.records(count)
            #if NATIVE_QUICK_BASELINE
            window.installBaseline(rows: rows)
            #else
            window.contentView = NSHostingView(rootView: SpikeDemo(rows: rows))
            #endif
        } catch {
            NSApp.presentError(error)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
