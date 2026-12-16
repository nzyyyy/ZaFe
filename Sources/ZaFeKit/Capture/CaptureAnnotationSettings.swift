import AppKit

@MainActor
final class CaptureAnnotationSettings {
    private let onChange: (Bool) -> Void
    private var activePreferenceTool: MarkupTool = .rectangle
    private var preferencePage = 0

    init(onChange: @escaping (Bool) -> Void = { _ in }) {
        self.onChange = onChange
    }

    func build(_ options: CaptureOptions) {
        let preferences = CaptureAnnotationPreferences.current
        options.menu("设置分类", items: ["通用", "工具行为", "工具栏", "色板", "快捷键"], selected: preferencePage,
                     rebuild: true) { [weak self] in self?.preferencePage = $0 }
        switch preferencePage {
        case 0:
            preference(options, "截图记住上次工具", \.rememberScreenshotTool)
            preference(options, "贴图记住上次工具", \.rememberPinTool)
            preference(options, "记住组内最后使用的工具", \.rememberGroupTool)
            preference(options, "共用工具颜色", \.commonColor)
            preference(options, "用滚轮调整标注", \.scrollAdjusts)
            preference(options, "标注可以延伸至选区外", \.allowOutside)
            options.choices("二次编辑", preferences.reediting) { CaptureAnnotationPreferences.current.reediting = $0 }
            preference(options, "右键快速标注", \.quickMark)
            options.slider("快速标注边距", preferences.quickPadding, 0...999) { CaptureAnnotationPreferences.current.quickPadding = $0 }
        case 1:
            preference(options, "显示图形圆角与内径控制点", \.showShapeControls)
            preference(options, "显示箭头弯曲控制点", \.showBend)
            preference(options, "双击箭头编辑说明", \.arrowNoteOnDoubleClick)
            preference(options, "矩形橡皮擦可二次编辑", \.eraseReediting)
            preference(options, "荧光笔默认吸附 45°", \.highlightSnap)
            let angles: [CGFloat] = [0, 45, 30, 15, 10, 5]
            options.menu("画笔直线规则", items: ["自由角度", "45°", "30°", "15°", "10°", "5°"],
                         selected: angles.firstIndex(of: preferences.angles) ?? 0) {
                CaptureAnnotationPreferences.current.angles = angles[$0]
            }
            options.menu("画笔光标", items: ["十字和圆点", "十字", "圆点"], selected: preferences.pencilCursor ?? 0) {
                CaptureAnnotationPreferences.current.pencilCursor = $0
            }
            options.slider("画笔最大宽度", CGFloat(preferences.pencilMax ?? 120), 1...999) {
                CaptureAnnotationPreferences.current.pencilMax = Int($0)
            }
            preference(options, "删除序号时补号", \.fillNumberGaps)
            preference(options, "数字序号从零开始", \.startAtZero)
            options.toggle("跨图片连续计数", preferences.globalCount) {
                CaptureAnnotationPreferences.current.globalCount = $0
                if !$0 { CaptureAnnotationPreferences.current.nextNumbers = [:] }
            }
            preference(options, "进入自动马赛克后处理隐私目标", \.autoPrivacy)
            preference(options, "截图时自动添加水印", \.automaticWatermark)
        case 2:
            toolbarOptions(options)
        case 3:
            paletteOptions(options, highlighter: false)
            paletteOptions(options, highlighter: true)
        default:
            shortcutOptions(options)
        }
    }

    private func preference(_ options: CaptureOptions, _ title: String, _ key: WritableKeyPath<CaptureAnnotationPreferences, Bool>) {
        options.toggle(title, CaptureAnnotationPreferences.current[keyPath: key]) {
            CaptureAnnotationPreferences.current[keyPath: key] = $0
            self.onChange(false)
        }
    }

    private func paletteOptions(_ options: CaptureOptions, highlighter: Bool) {
        let key = highlighter ? \CaptureAnnotationPreferences.highlighterPalette : \CaptureAnnotationPreferences.palette
        let colors = CaptureAnnotationPreferences.current[keyPath: key] ?? MarkupDocument.colors.map(CaptureColor.init)
        options.field(highlighter ? "荧光笔色板" : "常用色板", colors.map(\.hex).joined(separator: " ")) { text in
            let parts = text.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init)
            let values = parts.compactMap { CaptureColor(hex: $0) }
            guard !values.isEmpty, values.count == parts.count, values.count <= 10 else { return }
            CaptureAnnotationPreferences.current[keyPath: key] = values
            self.onChange(false)
        }
        options.button(highlighter ? "恢复荧光笔色板" : "恢复常用色板", rebuild: true) {
            CaptureAnnotationPreferences.current[keyPath: key] = nil
            self.onChange(false)
        }
        if !highlighter { options.label("用空格分隔十六进制颜色，最多 10 项，可修改顺序。") }
    }

    private func toolbarOptions(_ options: CaptureOptions) {
        let groups = CaptureAnnotationPreferences.current.groups ?? CaptureToolbar.defaultGroups
        let tools = MarkupTool.allCases
        options.menu("工具", items: tools.map(\.title), selected: tools.firstIndex(of: activePreferenceTool) ?? 0, rebuild: true) {
            self.activePreferenceTool = tools[$0]
        }
        let index = groups.firstIndex(where: { $0.contains(activePreferenceTool) })
        options.menu("所在分组", items: ["隐藏"] + groups.compactMap { $0.first?.title } + ["新建独立分组"],
                     selected: index.map { $0 + 1 } ?? 0, rebuild: true) { selection in
            var updated = groups
            if let index { updated[index].removeAll { $0 == self.activePreferenceTool } }
            if selection == groups.count + 1 { updated.append([self.activePreferenceTool]) }
            else if selection > 0 { updated[selection - 1].append(self.activePreferenceTool) }
            self.saveGroups(updated)
        }
        if let index {
            options.button("设为组内首项", rebuild: true) {
                var updated = groups
                updated[index].removeAll { $0 == self.activePreferenceTool }
                updated[index].insert(self.activePreferenceTool, at: 0)
                self.saveGroups(updated)
            }
            if let item = groups[index].firstIndex(of: activePreferenceTool), item > 1 {
                options.button("在组内前移", rebuild: true) {
                    var updated = groups
                    updated[index].swapAt(item, item - 1)
                    self.saveGroups(updated)
                }
            }
            if let item = groups[index].firstIndex(of: activePreferenceTool), item > 0, item + 1 < groups[index].count {
                options.button("在组内后移", rebuild: true) {
                    var updated = groups
                    updated[index].swapAt(item, item + 1)
                    self.saveGroups(updated)
                }
            }
            if index > 0 {
                options.button("整组左移", rebuild: true) {
                    var updated = groups
                    updated.swapAt(index, index - 1)
                    self.saveGroups(updated)
                }
            }
            if index + 1 < groups.count {
                options.button("整组右移", rebuild: true) {
                    var updated = groups
                    updated.swapAt(index, index + 1)
                    self.saveGroups(updated)
                }
            }
        }
        options.button("恢复工具栏布局", rebuild: true) { self.saveGroups(CaptureToolbar.defaultGroups) }
    }

    private func saveGroups(_ groups: [[MarkupTool]]) {
        CaptureAnnotationPreferences.current.groups = groups.filter { !$0.isEmpty }
        onChange(true)
    }

    private func shortcutOptions(_ options: CaptureOptions) {
        let keys: [(String, UInt16)] = [("1",18),("2",19),("3",20),("4",21),("5",23),("6",22),("7",26),
                                        ("8",28),("9",25),("0",29),("-",27),("=",24),("[",33),("]",30),
                                        (";",41),("'",39),(",",43),(".",47),("/",44)]
        for tool in MarkupTool.allCases {
            let shortcuts = CaptureAnnotationPreferences.current.shortcuts ?? CaptureCanvas.defaultShortcuts
            let index = keys.firstIndex { $0.1 == shortcuts[tool] }.map { $0 + 1 } ?? 0
            options.menu(tool.title, items: ["无"] + keys.map { "⇧ " + $0.0 }, selected: index, rebuild: true) { choice in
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
        options.button("恢复默认快捷键", rebuild: true) { CaptureAnnotationPreferences.current.shortcuts = nil }
    }
}
