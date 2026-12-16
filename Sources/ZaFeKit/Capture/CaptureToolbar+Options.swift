import AppKit

@MainActor
extension CaptureToolbar {
    func showStyles(from button: NSView) {
        presentOptions(from: button) { [weak self] options in
            if let tool = self?.canvas?.tool { options.heading(tool.title + "样式") }
            self?.buildStyleOptions(options)
        }
    }

    func buildStyleOptions(_ options: CaptureOptions) {
        guard let canvas, let tool = canvas.tool else { return }
        let style = canvas.styledAnnotation?.appearance ?? canvas.toolStyle
        let palette = palette(for: tool)
        let fallback = palette.indices.contains(canvas.color) ? palette[canvas.color] : NSColor.systemRed
        let ink = canvas.styledAnnotation?.ink ?? style.color?.appKit ?? fallback
        func choose<T: CaptureStyleOption>(_ title: String, _ key: WritableKeyPath<CaptureStyle, T?>, _ value: T,
                                           allowed: [T]? = nil, rebuild: Bool = false) {
            options.choices(title, style[keyPath: key] ?? value, options: allowed, rebuild: rebuild) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func toggle(_ title: String, _ key: WritableKeyPath<CaptureStyle, Bool?>, _ value: Bool = false, rebuild: Bool = false) {
            options.toggle(title, style[keyPath: key] ?? value, rebuild: rebuild) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func slider(_ title: String, _ key: WritableKeyPath<CaptureStyle, CGFloat?>, _ value: CGFloat,
                    _ range: ClosedRange<CGFloat>, decimals: Int = 0) {
            options.slider(title, style[keyPath: key] ?? value, range, decimals: decimals) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func line() { choose("线型", \.line, .solid) }
        func radius() { slider("圆角", \.radius, 0, 0...50, decimals: 1) }
        func opacity(default value: CGFloat = 1) {
            options.slider("不透明度 %", (style.alpha ?? value) * 100, 0...100) { value in
                canvas.updateAppearance { $0.alpha = value / 100 }
            }
        }

        switch tool {
        case .rectangle, .ellipse:
            if let selected = canvas.selectedAnnotation {
                options.menu("形状", items: ["矩形", "椭圆"], selected: selected.tool == .ellipse ? 1 : 0, rebuild: true) {
                    canvas.tool = $0 == 0 ? .rectangle : .ellipse
                }
            }
            toggle("填充", \.fill, rebuild: true)
            if style.fill != true { line() }
            if (canvas.selectedAnnotation?.tool ?? tool) == .rectangle { radius() }
            else {
                slider("起始角度", \.arcStart, 0, -180...360)
                slider("扇区角度", \.arcSweep, 360, 1...360)
                options.slider("内径 %", (style.innerRadius ?? 0) * 100, 0...98) { value in
                    canvas.updateAppearance { $0.innerRadius = value / 100 }
                }
            }
            opacity()
        case .arrow:
            choose("箭头外形", \.arrow, .classic, rebuild: true)
            if style.arrow != .filled { line() }
            opacity()
            if canvas.selectedAnnotation != nil, !canvas.editingNote {
                options.button(style.note?.isEmpty == false ? "修改箭头说明" : "添加箭头说明") { [weak self] in
                    self?.closeOptions()
                    canvas.editNote()
                }
            }
            if style.note != nil || canvas.editingNote {
                toggle("说明始终水平", \.noteHorizontal)
                slider("说明字号 %", \.noteSize, 3, 1...30, decimals: 1)
                options.button("说明使用自动字号") { canvas.updateAppearance { $0.noteSize = nil } }
                textOptions(options, canvas: canvas, style: style.textStyle, wrapping: false)
                options.color("说明颜色", style.foreground ?? CaptureColor(ink)) { color in canvas.updateAppearance { $0.foreground = color } }
            }
        case .line:
            choose("绘制方式", \.lineMode, .straight, rebuild: true)
            if style.lineMode != .fill {
                line()
                choose("开始端点", \.firstEndpoint, .none)
                choose("结束端点", \.lastEndpoint, .none)
                toggle("尖角连接", \.sharpJoin)
                toggle("方形端点", \.squareCap)
            }
            opacity()
        case .pencil:
            line()
            opacity()
            toggle("平滑笔迹", \.smooth, true)
        case .highlight:
            if canvas.highlightShape == .rectangle || canvas.selectedAnnotation?.highlightShape == .rectangle { radius() }
            toggle("正片叠底", \.multiply)
            opacity(default: style.highlightAlpha)
        case .text:
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: true)
            opacity()
            if canvas.selectedAnnotation != nil {
                options.button(style.pointer == nil ? "添加指向箭头" : "隐藏指向箭头", rebuild: true) { canvas.togglePointer() }
            }
        case .number:
            let format = style.numberFormat ?? .decimal
            options.choices("编号形式", format, rebuild: true) { value in
                if !canvas.updateSelectedAnnotation({
                    let number = $0.number ?? 1
                    $0.appearance.numberFormat = value
                    $0.setNumber(number)
                }) {
                    canvas.updateAppearance { $0.numberFormat = value }
                }
            }
            choose("编号外观", \.badge, .solid)
            options.field("下一个编号", String(canvas.nextNumber)) { if let value = Int($0) { canvas.setNextNumber(value) } }
            options.button("重置接下来的编号", rebuild: true) { canvas.setNextNumber(nil) }
            slider("编号文字比例", \.numberScale, 1, 0.4...2, decimals: 1)
            slider("箭头粗细比例", \.arrowScale, 1, 0.4...2, decimals: 1)
            choose("箭头端点", \.lastEndpoint, .triangle)
            options.color("编号前景色", style.foreground ?? CaptureColor(.white)) { color in canvas.updateAppearance { $0.foreground = color } }
            if let mark = canvas.selectedAnnotation, let current = mark.number {
                options.field("当前编号", String(current)) { value in
                    if let number = Int(value), (0...999_999).contains(number) {
                        canvas.updateSelectedAnnotation { $0.setNumber(number) }
                    }
                }
                options.button(style.pointer == nil ? "添加指向箭头" : "隐藏指向箭头", rebuild: true) { canvas.togglePointer() }
                options.button("编辑序号说明") { [weak self] in self?.closeOptions(); canvas.editNote() }
            }
            toggle("说明导向线", \.noteGuide)
            slider("说明字号 %", \.noteSize, 3, 1...30, decimals: 1)
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: true)
        case .mosaic, .autoMosaic:
            if tool == .mosaic { choose("覆盖方式", \.area, .rectangle, allowed: [.rectangle, .brush], rebuild: true) }
            choose("处理效果", \.redaction, .pixelate, allowed: tool == .mosaic ? nil : [.pixelate, .blur], rebuild: true)
            if style.redaction == .blur { slider("模糊强度", \.blurStrength, 12, 1...100) }
            else if style.redaction != .repair { slider("像素化强度", \.pixelStrength, 14, 1...100) }
            if tool == .mosaic, style.area != .brush { radius() }
            if tool == .autoMosaic {
                options.toggle("同步相同内容", CaptureAnnotationPreferences.current.syncRedactions) {
                    CaptureAnnotationPreferences.current.syncRedactions = $0
                    canvas.needsDisplay = true
                }
            }
            return
        case .eraser:
            choose("擦除方式", \.area, .brush, allowed: [.rectangle, .brush], rebuild: true)
            if style.area == .rectangle { radius() }
            options.button("清除全部标注") { [weak self] in self?.closeOptions(); canvas.clearAnnotations() }
            return
        case .spotlight:
            choose("亮区形状", \.area, .rectangle, allowed: [.rectangle, .ellipse], rebuild: true)
            if style.area != .ellipse { radius() }
            toggle("描边", \.fill)
            opacity(default: 0.7)
        case .magnifier:
            choose("取样形状", \.area, .rectangle, allowed: [.rectangle, .ellipse], rebuild: true)
            if style.area != .ellipse { radius() }
            slider("放大倍率", \.magnification, 2, 1...8, decimals: 1)
            choose("连线", \.link, .line)
            toggle("包含下层标注", \.sampleMarks)
            toggle("显示像素边缘", \.pixelated)
            toggle("放大区阴影", \.shadow)
        case .watermark:
            let text = canvas.document.marks.last(where: { $0.tool == .watermark })?.text ?? ""
            options.field("水印内容", text) { canvas.updateWatermark($0) }
            options.button("插入截图时间", rebuild: true) {
                let value = canvas.document.marks.last(where: { $0.tool == .watermark })?.text ?? ""
                canvas.updateWatermark(value + "$yyyy-MM-dd HH:mm:ss$")
            }
            choose("排列位置", \.watermarkPosition, .tiled, rebuild: true)
            if style.watermarkPosition == nil || style.watermarkPosition == .tiled {
                slider("平铺间距", \.gap, 20, 0...100)
                slider("平铺角度", \.watermarkAngle, -30, -90...90)
            }
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: false, watermark: true)
            opacity(default: 0.3)
            options.button("清除水印", rebuild: true) { canvas.updateWatermark("") }
        }
        options.color(tool == .spotlight ? "描边颜色" : "自定义颜色", CaptureColor(ink)) { canvas.updateInk(canvas.color, custom: $0) }
    }

    func textOptions(_ options: CaptureOptions, canvas: CaptureCanvas, style: CaptureTextStyle,
                             wrapping: Bool, watermark: Bool = false) {
        func change(_ action: @escaping (inout CaptureTextStyle) -> Void) {
            canvas.updateAppearance { action(&$0.textStyle) }
        }
        let families = ["系统字体"] + NSFontManager.shared.availableFontFamilies
        options.menu("字体", items: families, selected: families.firstIndex(of: style.family ?? "系统字体") ?? 0) { index in
            change { $0.family = index == 0 ? nil : families[index] }
        }
        options.toggle("粗体", style.bold == true) { value in change { $0.bold = value } }
        options.toggle("斜体", style.italic == true) { value in change { $0.italic = value } }
        options.toggle("文字描边", (style.outline ?? 0) > 0, rebuild: true) { value in change { $0.outline = value ? 0.3 : nil } }
        if (style.outline ?? 0) > 0 {
            options.slider("描边粗细 %", style.outline ?? 0.3, 0.1...3, decimals: 1) { value in change { $0.outline = value } }
            options.color("描边颜色", style.outlineColor ?? CaptureColor(.black)) { value in change { $0.outlineColor = value } }
        }
        if !watermark {
            options.toggle("文字背景", style.background != nil, rebuild: true) { value in
                change { $0.background = value ? CaptureColor(.black.withAlphaComponent(0.65)) : nil }
            }
            if let background = style.background {
                options.color("背景颜色", background) { value in change { $0.background = value } }
                options.slider("背景透明度 %", (style.backgroundAlpha ?? background.alpha) * 100, 0...100) { value in
                    change { $0.backgroundAlpha = value / 100 }
                }
                options.slider("背景圆角", style.backgroundRadius ?? 0, 0...12, decimals: 1) { value in change { $0.backgroundRadius = value } }
                options.slider("背景内边距", style.padding ?? 1, 0...12, decimals: 1) { value in change { $0.padding = value } }
            }
        }
        if wrapping {
            options.choices("自动换行", style.wrap ?? .word) { value in change { $0.wrap = value } }
        }
    }

    func showImageEffect(from button: NSView) {
        presentOptions(from: button) { [weak self] options in
            guard let self, let canvas else { return }
            let effect = canvas.document.imageEffect
            @MainActor func update(_ action: (inout CaptureImageEffect) -> Void) {
                action(&canvas.document.imageEffect)
                if CaptureAnnotationPreferences.current.imageEffect != nil {
                    CaptureAnnotationPreferences.current.imageEffect = canvas.document.imageEffect
                }
                canvas.superview?.needsDisplay = true
                canvas.needsDisplay = true
                canvas.changed?()
                refreshTool()
            }
            options.choices("截图效果", effect.kind, rebuild: true) { kind in update { $0.kind = kind } }
            if effect.kind != .none {
                options.slider("强度", effect.strength, 1...100) { value in update { $0.strength = value } }
                options.color("颜色", effect.color) { color in update { $0.color = color } }
            }
            options.toggle("每次截图都使用", CaptureAnnotationPreferences.current.imageEffect != nil) {
                CaptureAnnotationPreferences.current.imageEffect = $0 ? canvas.document.imageEffect : nil
            }
        }
    }

    func showPreferences(from button: NSView) {
        presentOptions(from: button) { [weak self] in self?.preferences.build($0) }
    }
}
