import AppKit

@MainActor
final class CaptureAnnotationSettings {
    struct Row: Encodable, Equatable {
        let title: String
        let kind: String
        let value: String
        var tool: MarkupTool?
        var items: [String] = []
        var minimum: Int?
        var maximum: Int?
    }

    private let onChange: (Bool) -> Void
    private var category = 0

    init(onChange: @escaping (Bool) -> Void = { _ in }) {
        self.onChange = onChange
    }

    // During an active capture the inline inspector must not activate the settings window.
    func build(_ options: CaptureOptions) {
        let pages: [SettingsPage] = [.annotationGeneral, .behavior, .tools, .palette, .shortcuts]
        options.menu("设置分类", items: ["通用", "工具行为", "工具栏", "色板", "快捷键"], selected: category,
                     rebuild: true) { [weak self] in self?.category = $0 }
        let page = pages[category]
        for row in build(page) {
            if page == .tools && row.kind == "toggle" { continue }
            let change: (String) -> Void = { [weak self] value in
                try? self?.apply(title: row.title, value: value)
                self?.onChange(page == .tools)
            }
            switch row.kind {
            case "toggle": options.toggle(row.title, row.value == "true") { change(String($0)) }
            case "menu": options.menu(row.title, items: row.items, selected: Int(row.value) ?? 0, rebuild: true) { change(String($0)) }
            case "button": options.button(row.title, rebuild: true) { change("") }
            case "field": options.field(row.title, row.value, action: change)
            case "number":
                options.slider(row.title, CGFloat(Int(row.value) ?? 0), CGFloat(row.minimum ?? 0)...CGFloat(row.maximum ?? 999)) { change(String(Int($0))) }
            default: options.label(row.title)
            }
        }
    }

    private var activePreferenceTool: MarkupTool = .rectangle
    private var rows: [Row] = []
    private var actions: [String: (String) throws -> Void] = [:]

    func apply(title: String, value: String) throws {
        guard let action = actions[title] else { throw AppActionError.invalidRequest }
        try action(value)
    }

    func build(_ page: SettingsPage) -> [Row] {
        rows.removeAll()
        actions.removeAll()
        let preferences = CaptureAnnotationPreferences.current
        switch page {
        case .annotationGeneral:
            preference("截图记住上次工具", \.rememberScreenshotTool)
            preference("贴图记住上次工具", \.rememberPinTool)
            preference("记住组内最后使用的工具", \.rememberGroupTool)
            preference("用滚轮调整标注", \.scrollAdjusts)
            preference("标注可以延伸至选区外", \.allowOutside)
            choices("二次编辑", preferences.reediting) { CaptureAnnotationPreferences.current.reediting = $0 }
            preference("右键快速标注", \.quickMark)
            slider("快速标注边距", preferences.quickPadding, 0...999) { CaptureAnnotationPreferences.current.quickPadding = $0 }
            button("恢复默认行为") {
                let defaults = CaptureAnnotationPreferences()
                CaptureAnnotationPreferences.current.scrollAdjusts = defaults.scrollAdjusts
                CaptureAnnotationPreferences.current.allowOutside = defaults.allowOutside
                CaptureAnnotationPreferences.current.rememberScreenshotTool = defaults.rememberScreenshotTool
                CaptureAnnotationPreferences.current.rememberPinTool = defaults.rememberPinTool
            }
        case .behavior:
            preference("显示图形圆角与内径控制点", \.showShapeControls)
            preference("显示箭头弯曲控制点", \.showBend)
            preference("双击箭头编辑说明", \.arrowNoteOnDoubleClick)
            preference("矩形橡皮擦可二次编辑", \.eraseReediting)
            preference("荧光笔默认吸附 45°", \.highlightSnap)
            let angles: [CGFloat] = [0, 45, 30, 15, 10, 5]
            menu("画笔直线规则", items: ["自由角度", "45°", "30°", "15°", "10°", "5°"],
                         selected: angles.firstIndex(of: preferences.angles) ?? 0) {
                CaptureAnnotationPreferences.current.angles = angles[$0]
            }
            menu("画笔光标", items: ["十字和圆点", "十字", "圆点"], selected: preferences.pencilCursor ?? 0) {
                CaptureAnnotationPreferences.current.pencilCursor = $0
            }
            slider("画笔最大宽度", CGFloat(preferences.pencilMax ?? 120), 1...999) {
                CaptureAnnotationPreferences.current.pencilMax = Int($0)
            }
            preference("删除序号时补号", \.fillNumberGaps)
            preference("数字序号从零开始", \.startAtZero)
            toggle("跨图片连续计数", preferences.globalCount) {
                CaptureAnnotationPreferences.current.globalCount = $0
                if !$0 { CaptureAnnotationPreferences.current.nextNumbers = [:] }
            }
            preference("进入自动马赛克后处理隐私目标", \.autoPrivacy)
            preference("截图时自动添加水印", \.automaticWatermark)
        case .tools:
            toolbarOptions()
        case .palette:
            paletteOptions(highlighter: false)
            paletteOptions(highlighter: true)
        case .shortcuts:
            shortcutOptions()
        case .style:
            slider("矩形线宽", CGFloat(preferences.sizes[.rectangle] ?? 3), 1...120) {
                CaptureAnnotationPreferences.current.sizes[.rectangle] = Int($0)
            }
            choices("矩形线型", preferences.styles[.rectangle]?.line ?? .solid) {
                CaptureAnnotationPreferences.current.styles[.rectangle, default: CaptureStyle()].line = $0
            }
            button("恢复默认样式") {
                CaptureAnnotationPreferences.current.sizes[.rectangle] = nil
                CaptureAnnotationPreferences.current.styles[.rectangle]?.line = nil
            }
        default: break
        }
        return rows
    }

    private func preference(_ title: String, _ key: WritableKeyPath<CaptureAnnotationPreferences, Bool>) {
        toggle(title, CaptureAnnotationPreferences.current[keyPath: key]) {
            CaptureAnnotationPreferences.current[keyPath: key] = $0
        }
    }

    private func paletteOptions(highlighter: Bool) {
        let key = highlighter ? \CaptureAnnotationPreferences.highlighterPalette : \CaptureAnnotationPreferences.palette
        let colors = CaptureAnnotationPreferences.current[keyPath: key] ?? MarkupDocument.colors.map(CaptureColor.init)
        field(highlighter ? "荧光笔色板" : "常用色板", colors.map(\.hex).joined(separator: " ")) { text in
            let parts = text.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init)
            let values = parts.compactMap { CaptureColor(hex: $0) }
            guard !values.isEmpty, values.count == parts.count, values.count <= 10 else { throw AppActionError.invalidRequest }
            CaptureAnnotationPreferences.current[keyPath: key] = values
        }
        button(highlighter ? "恢复荧光笔色板" : "恢复常用色板") {
            CaptureAnnotationPreferences.current[keyPath: key] = nil
        }
        if !highlighter { label("用空格分隔十六进制颜色，最多 10 项，可修改顺序。") }
    }

    private func toolbarOptions() {
        let groups = CaptureAnnotationPreferences.current.groups ?? CaptureToolbar.defaultGroups
        let tools = MarkupTool.allCases
        let visible = groups.flatMap { $0 }
        for tool in visible + tools.filter({ !visible.contains($0) }) {
            toggle(tool.title, visible.contains(tool), tool: tool) { enabled in
                var updated = groups
                if enabled {
                    guard !updated.joined().contains(tool) else { return }
                    let siblings = CaptureToolbar.defaultGroups.first { $0.contains(tool) } ?? []
                    if let i = updated.firstIndex(where: { $0.contains(where: siblings.contains) }) {
                        updated[i].append(tool)
                    } else { updated.append([tool]) }
                } else {
                    updated = updated.map { $0.filter { $0 != tool } }
                }
                Self.saveGroups(updated)
            }
        }

        menu("工具", items: tools.map(\.title), selected: tools.firstIndex(of: activePreferenceTool) ?? 0) { [weak self] in
            self?.activePreferenceTool = tools[$0]
        }
        let tool = activePreferenceTool
        let index = groups.firstIndex(where: { $0.contains(tool) })
        menu("所在分组", items: ["隐藏"] + groups.compactMap { $0.first?.title } + ["新建独立分组"],
                     selected: index.map { $0 + 1 } ?? 0) { selection in
            var updated = groups
            if let index { updated[index].removeAll { $0 == tool } }
            if selection == groups.count + 1 { updated.append([tool]) }
            else if selection > 0 { updated[selection - 1].append(tool) }
            Self.saveGroups(updated)
        }
        if let index {
            button("设为组内首项") {
                var updated = groups
                updated[index].removeAll { $0 == tool }
                updated[index].insert(tool, at: 0)
                Self.saveGroups(updated)
            }
            if let item = groups[index].firstIndex(of: activePreferenceTool), item > 1 {
                button("在组内前移") {
                    var updated = groups
                    updated[index].swapAt(item, item - 1)
                    Self.saveGroups(updated)
                }
            }
            if let item = groups[index].firstIndex(of: activePreferenceTool), item > 0, item + 1 < groups[index].count {
                button("在组内后移") {
                    var updated = groups
                    updated[index].swapAt(item, item + 1)
                    Self.saveGroups(updated)
                }
            }
            if index > 0 {
                button("整组左移") {
                    var updated = groups
                    updated.swapAt(index, index - 1)
                    Self.saveGroups(updated)
                }
            }
            if index + 1 < groups.count {
                button("整组右移") {
                    var updated = groups
                    updated.swapAt(index, index + 1)
                    Self.saveGroups(updated)
                }
            }
        }
        button("恢复工具栏布局") { Self.saveGroups(CaptureToolbar.defaultGroups) }
    }

    private static func saveGroups(_ groups: [[MarkupTool]]) {
        CaptureAnnotationPreferences.current.groups = groups.filter { !$0.isEmpty }
    }

    private func shortcutOptions() {
        let keys: [(String, UInt16)] = [("1",18),("2",19),("3",20),("4",21),("5",23),("6",22),("7",26),
                                        ("8",28),("9",25),("0",29),("-",27),("=",24),("[",33),("]",30),
                                        (";",41),("'",39),(",",43),(".",47),("/",44)]
        for tool in MarkupTool.allCases {
            let shortcuts = CaptureAnnotationPreferences.current.shortcuts ?? CaptureCanvas.defaultShortcuts
            let index = keys.firstIndex { $0.1 == shortcuts[tool] }.map { $0 + 1 } ?? 0
            menu(tool.title, items: ["无"] + keys.map { "⇧ " + $0.0 }, selected: index) { choice in
                var updated = shortcuts
                updated[tool] = nil
                if choice > 0 {
                    let key = keys[choice - 1].1
                    updated = updated.filter { $0.value != key }
                    updated[tool] = key
                }
                CaptureAnnotationPreferences.current.shortcuts = updated
            }
        }
        button("恢复默认快捷键") { CaptureAnnotationPreferences.current.shortcuts = nil }
    }

    private func toggle(_ title: String, _ value: Bool, tool: MarkupTool? = nil, action: @escaping (Bool) -> Void) {
        rows.append(Row(title: title, kind: "toggle", value: String(value), tool: tool))
        actions[title] = {
            guard let enabled = Bool($0) else { throw AppActionError.invalidRequest }
            action(enabled)
        }
    }

    private func menu(_ title: String, items: [String], selected: Int, action: @escaping (Int) -> Void) {
        rows.append(Row(title: title, kind: "menu", value: String(selected), items: items))
        actions[title] = {
            guard let i = Int($0), items.indices.contains(i) else { throw AppActionError.invalidRequest }
            action(i)
        }
    }

    private func choices<T: CaptureStyleOption>(_ title: String, _ value: T, action: @escaping (T) -> Void) {
        let items = Array(T.allCases)
        menu(title, items: items.map(\.title), selected: items.firstIndex(of: value) ?? 0) { action(items[$0]) }
    }

    private func slider(_ title: String, _ value: CGFloat, _ range: ClosedRange<CGFloat>, action: @escaping (CGFloat) -> Void) {
        rows.append(Row(title: title, kind: "number", value: String(Int(value)), minimum: Int(range.lowerBound), maximum: Int(range.upperBound)))
        actions[title] = {
            guard let i = Int($0), range.contains(CGFloat(i)) else { throw AppActionError.invalidRequest }
            action(CGFloat(i))
        }
    }

    private func field(_ title: String, _ value: String, action: @escaping (String) throws -> Void) {
        rows.append(Row(title: title, kind: "field", value: value))
        actions[title] = action
    }

    private func button(_ title: String, action: @escaping () -> Void) {
        rows.append(Row(title: title, kind: "button", value: ""))
        actions[title] = { _ in action() }
    }

    private func label(_ title: String) {
        rows.append(Row(title: title, kind: "label", value: ""))
    }
}
