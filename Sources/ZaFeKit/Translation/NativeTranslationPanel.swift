import AppKit
import SwiftUI
import Translation

/// 原生翻译浮窗宿主：复用 TranslationController、TranslationModel 和系统翻译会话。
@MainActor @Observable
final class NativeTranslationPanelController: NSObject {
    private weak var translation: TranslationController?
    let panel: QuickPanel
    private(set) var systemLanguages: [Locale.Language] = []
    var isComposing = false
    var editorFocused = false
    var inputTooLong = false
    @ObservationIgnored weak var sourceAnchor: NSView?
    @ObservationIgnored weak var targetAnchor: NSView?

    func endEditingSession() {
        focusTask?.cancel()
        inputTooLong = false
        if let editor = editor as? NativeTranslationTextView, editor.hasMarkedText() {
            editor.cancelComposition(restoring: translation?.model.text ?? "")
        }
    }
    @ObservationIgnored weak var editor: NSTextView?
    @ObservationIgnored private var hosting: PanelHostingView<NativeTranslationPanel>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?

    init(translation: TranslationController, panel: QuickPanel) {
        self.translation = translation
        self.panel = panel
        super.init()
        let host = PanelHostingView(rootView: NativeTranslationPanel(translation: translation, host: self))
        host.sizingOptions = []
        host.themeProvider = { [weak translation] in translation?.settings.workspaceTheme ?? .native }
        let bounds = panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 510, height: 560)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.backgroundColor = .clear
        hosting = host
        Task { @MainActor [weak self] in
            let languages = await TranslationLanguages.supported()
            guard !Task.isCancelled else { return }
            self?.systemLanguages = languages
        }
    }

    func prepare() {
        focusSource()
    }

    func refreshTheme() {
        hosting?.needsLayout = true
        hosting?.layoutSubtreeIfNeeded()
    }

    func close() {
        focusTask?.cancel()
        focusTask = nil
        isComposing = false
        editorFocused = false
        editor = nil
        hosting = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func focusSource() {
        guard let translation, translation.model.focusOnOpen else { return }
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            await Task.yield()
            for _ in 0..<12 {
                guard !Task.isCancelled, let self, self.panel.isVisible,
                      self.translation?.model.focusOnOpen == true else { return }
                if let editor = self.editor, editor.window != nil {
                    self.panel.makeFirstResponder(editor)
                    let length = (editor.string as NSString).length
                    editor.setSelectedRange(NSRange(location: length, length: 0))
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
        }
    }

    func setComposing(_ composing: Bool) {
        if isComposing != composing { isComposing = composing }
    }

    func setEditorFocused(_ focused: Bool) {
        if editorFocused != focused { editorFocused = focused }
    }

    @discardableResult
    func setText(_ text: String) -> Bool {
        guard let translation else { return false }
        guard text.utf8.count <= HistoryLimits.maximumItemBytes else { return false }
        if translation.model.text != text { translation.model.text = text }
        return true
    }

    var clipboardHint: String? {
        guard let translation, translation.model.text.isEmpty else { return nil }
        switch translation.issue {
        case .clipboardDenied: return "无法读取剪贴板，可按 ⌘V 粘贴"
        case .clipboardEmpty: return "剪贴板中没有文本"
        case nil: return nil
        }
    }

    func sourceLabel() -> String {
        guard let translation else { return "自动识别" }
        let model = translation.model
        if let source = model.source { return TranslationLanguages.label(source) }
        if let detected = model.detectedSource { return "自动 · \(TranslationLanguages.label(detected))" }
        return "自动识别"
    }

    func targetLabel() -> String {
        guard let translation else { return "简体中文" }
        switch translation.model.target {
        case .automatic:
            return "自动 · \(TranslationLanguages.label(translation.model.resolvedTarget))"
        case .language(let language):
            return TranslationLanguages.label(language)
        }
    }

    func engineTag(_ entry: TranslationEnginePreference) -> String {
        switch entry.engine {
        case .apple: "A"
        case .online: "AI"
        case .youdao: "有"
        case .deepL: "D"
        }
    }

    func engineStatus(_ entry: TranslationEnginePreference) -> String {
        guard let translation else { return "" }
        let run = translation.model.run(for: entry.id)
        if run.map(translation.isExpanded) == true { return "" }
        if let run {
            switch run.state {
            case .running: return "翻译中"
            case .success: return "译文就绪"
            case .failure: return "可重试"
            }
        }
        if !translation.settings.isTranslationEngineAvailable(entry) { return "未配置" }
        return translation.model.canTranslate ? "点击翻译" : ""
    }

    // MARK: - Language menus

    func makeSourceLanguageMenu() -> NSMenu {
        let menu = NSMenu()
        guard let translation else { return menu }
        let automatic = NSMenuItem(title: sourceAutomaticTitle(translation),
                                   action: #selector(selectSourceItem(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.representedObject = ""
        automatic.state = translation.model.source == nil ? .on : .off
        menu.addItem(automatic)
        let choices = TranslationLanguages.options(
            TranslationLanguages.choices(
                for: translation.settings.enabledTranslationEngines,
                system: systemLanguages,
                isTarget: false
            ),
            including: translation.model.source
        )
        for language in choices {
            let item = NSMenuItem(title: TranslationLanguages.label(language),
                                  action: #selector(selectSourceItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TranslationLanguages.identifier(language)
            item.state = translation.model.source.map { TranslationLanguages.identifier($0) } == item.representedObject as? String ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    func makeTargetLanguageMenu() -> NSMenu {
        let menu = NSMenu()
        guard let translation else { return menu }
        let automatic = NSMenuItem(
            title: "自动 · \(TranslationLanguages.label(translation.model.resolvedTarget))",
            action: #selector(selectTargetItem(_:)), keyEquivalent: ""
        )
        automatic.target = self
        automatic.representedObject = "auto"
        automatic.state = translation.model.target == .automatic ? .on : .off
        menu.addItem(automatic)
        let current = translation.model.target == .automatic ? nil : translation.model.resolvedTarget
        let choices = TranslationLanguages.options(
            TranslationLanguages.choices(for: translation.settings.enabledTranslationEngines, system: systemLanguages),
            including: current
        )
        for language in choices {
            let item = NSMenuItem(title: TranslationLanguages.label(language),
                                  action: #selector(selectTargetItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TranslationLanguages.identifier(language)
            item.state = translation.model.target == .language(language) ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    func showSourceLanguageMenu() {
        popUp(makeSourceLanguageMenu(), at: sourceAnchor)
    }

    func showTargetLanguageMenu() {
        popUp(makeTargetLanguageMenu(), at: targetAnchor)
    }

    private func sourceAutomaticTitle(_ translation: TranslationController) -> String {
        if let detected = translation.model.detectedSource {
            return "自动 · \(TranslationLanguages.label(detected))"
        }
        return "自动识别"
    }

    @objc private func selectSourceItem(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        selectSource(value.isEmpty ? nil : Locale.Language(identifier: value))
    }

    @objc private func selectTargetItem(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        selectTarget(value == "auto" ? .automatic : .language(Locale.Language(identifier: value)))
    }

    func selectSource(_ language: Locale.Language?) {
        translation?.model.source = language
    }

    func selectTarget(_ target: TranslationTarget) {
        translation?.model.target = target
    }

    private func popUp(_ menu: NSMenu, at anchor: NSView?) {
        guard let anchor, anchor.window != nil else { return }
        let y = anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: y), in: anchor)
    }
}

private struct TranslationMenuAnchor: NSViewRepresentable {
    let register: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        register(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct NativeTranslationPanel: View {
    let translation: TranslationController
    let host: NativeTranslationPanelController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var theme: WorkspaceTheme { translation.settings.workspaceTheme }
    private var model: TranslationModel { translation.model }
    private var settings: AppSettings { translation.settings }
    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency)
    }

    private var headerHeight: CGFloat { theme == .graphite ? 43 : 49 }
    private var mode: String {
        switch model.origin {
        case .input: "input"
        case .clipboard: "clipboard"
        case .selection: "selection"
        }
    }

    private let modes: [(id: String, title: String)] = [
        ("input", "输入翻译"),
        ("clipboard", "剪贴板翻译"),
        ("selection", "划词翻译"),
    ]

    private var fieldShape: RoundedRectangle { RoundedRectangle(cornerRadius: fieldRadius) }
    private var fieldRadius: CGFloat {
        switch theme {
        case .native: 14
        case .paper: 2
        case .graphite: 4
        case .comic: 1
        case .pixel: 0
        case .geometry: 0
        case .collage: 2
        case .blueprint: 1
        case .deco: 1
        }
    }
    private var fieldFill: Color { theme == .pixel ? theme.rail : style.canvas }
    private var fieldBorder: Color { [.comic, .geometry].contains(theme) ? style.ink : style.line }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    modeBar
                    sourceEditor
                    languageRow
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    if let hint = host.inputTooLong ? "原文超过 20 MB，已拒绝本次编辑，请缩短后重试。" : host.clipboardHint {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(style.muted)
                            .padding(.bottom, settings.enabledTranslationEntries.isEmpty ? 0 : 7)
                    }
                    engineList
                }
                .padding(.horizontal, 13)
                .padding(.top, 11)
                .padding(.bottom, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(style.ink)
        .padding(style.edge)
        .background(style.glass)
        .overlay {
            RoundedRectangle(cornerRadius: theme.panelRadius)
                .strokeBorder(style.separator, lineWidth: style.edge)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
        .workspaceTheme(theme)
        .ignoresSafeArea()
        .background(alignment: .topLeading) {
            TranslationAppleSessionHost(model: model)
                .frame(width: 1, height: 1)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Label("翻译", systemImage: "character.bubble").bold()
                .padding(.horizontal, theme == .collage ? 8 : 0)
                .padding(.vertical, 3)
                .background(theme == .collage ? Color(nsColor: WorkspaceTheme.Palette.color(0xd8c4e9)) : .clear)
                .rotationEffect(.degrees(theme == .collage ? -1.5 : 0))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: headerHeight)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
            style.tool("slider.horizontal.3", label: "管理引擎") {
                translation.onManageEngines?()
            }
            style.tool(translation.isPinned ? "pin.fill" : "pin",
                       label: translation.isPinned ? "取消置顶" : "置于前台",
                       selected: translation.isPinned) {
                translation.isPinned.toggle()
            }
            style.tool("xmark", label: "关闭", plain: true) {
                translation.dismiss()
            }
        }
        .foregroundStyle(theme == .native ? style.ink : theme.chromeInk)
        .padding(.horizontal, 13)
        .frame(height: headerHeight)
        .background(style.chrome)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill([.comic, .geometry].contains(theme) ? style.ink : style.line)
                .frame(height: [.comic, .geometry].contains(theme) ? 2 : 1)
        }
    }

    private var modeBar: some View {
        HStack(spacing: 7) {
            ForEach(modes, id: \.id) { item in
                Button {
                    switchMode(item.id)
                } label: {
                    Text(item.title)
                }
                .buttonStyle(TranslationControlButtonStyle(selected: mode == item.id))
                .accessibilityAddTraits(mode == item.id ? .isSelected : [])
            }
        }
        .padding(.bottom, 9)
    }

    @State private var editorHeight: CGFloat = 73
    @GestureState private var resizeDelta: CGFloat = 0

    private func boundedHeight(_ height: CGFloat) -> CGFloat {
        min(260, max(73, height))
    }

    private var sourceEditor: some View {
        NativeTranslationSourceEditor(
            text: model.text,
            entryID: model.entryID,
            ink: NSColor(style.ink),
            accent: NSColor(style.accent),
            placeholderColor: NSColor(style.muted).withAlphaComponent(0.72),
            onRegister: { host.editor = $0 },
            onTextChange: { host.setText($0) },
            onLimitChange: { host.inputTooLong = $0 },
            onComposingChange: { host.setComposing($0) },
            onFocusChange: { host.setEditorFocused($0) }
        )
        .frame(height: boundedHeight(editorHeight + resizeDelta))
        .background(fieldFill, in: fieldShape)
        .overlay {
            fieldShape.strokeBorder(fieldBorder, lineWidth: 1)
        }
        .overlay {
            if host.editorFocused {
                fieldShape.strokeBorder(style.accent, lineWidth: 2).padding(-2)
            }
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(style.muted)
                .frame(width: 32, height: 12)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($resizeDelta) { value, delta, _ in delta = value.translation.height }
                    .onEnded { editorHeight = boundedHeight(editorHeight + $0.translation.height) })
                .accessibilityLabel("原文框高度")
                .accessibilityValue("\(Int(editorHeight)) 点")
                .accessibilityAdjustableAction { direction in
                    editorHeight = boundedHeight(editorHeight + (direction == .increment ? 24 : -24))
                }
        }
    }

    private var languageRow: some View {
        HStack(spacing: 5) {
            Button {
                host.showSourceLanguageMenu()
            } label: {
                HStack(spacing: 6) {
                    Text(host.sourceLabel()).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9)).accessibilityHidden(true)
                }
            }
            .buttonStyle(TranslationControlButtonStyle(kind: .select))
            .background(TranslationMenuAnchor { host.sourceAnchor = $0 })
            .help("选择源语言 · \(host.sourceLabel())")
            .accessibilityLabel("源语言")
            .accessibilityValue(host.sourceLabel())

            Image(systemName: "arrow.up.right")
                .font(.system(size: 12))
                .foregroundStyle(style.ink)
                .accessibilityHidden(true)

            Button {
                host.showTargetLanguageMenu()
            } label: {
                HStack(spacing: 6) {
                    Text(host.targetLabel()).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9)).accessibilityHidden(true)
                }
            }
            .buttonStyle(TranslationControlButtonStyle(kind: .select))
            .background(TranslationMenuAnchor { host.targetAnchor = $0 })
            .help("选择目标语言 · \(host.targetLabel())")
            .accessibilityLabel("目标语言")
            .accessibilityValue(host.targetLabel())

            Spacer(minLength: 0)
            Text("⌘↩")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(style.ink)
                .help("优先使用排序靠前的可用引擎")
                .accessibilityLabel("快捷键 Command Return")
            Button {
                translation.submit()
            } label: {
                Label("翻译", systemImage: "character.bubble")
            }
            .buttonStyle(TranslationControlButtonStyle(prominent: true))
            .disabled(!model.canTranslate || settings.enabledTranslationEntries.isEmpty)
        }
    }

    @ViewBuilder private var engineList: some View {
        let entries = settings.enabledTranslationEntries
        if entries.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 27))
                    .foregroundStyle(style.muted)
                Text("没有启用的翻译引擎")
                    .font(.system(size: 14, weight: .semibold))
                Button {
                    translation.onManageEngines?()
                } label: {
                    Label("管理引擎", systemImage: "sparkles")
                }
                .buttonStyle(TranslationControlButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(22)
            .frame(minHeight: 140)
        } else {
            VStack(spacing: 7) {
                ForEach(entries) { entry in
                    NativeTranslationEngineCard(translation: translation, entry: entry, host: host, style: style)
                }
            }
        }
    }

    private func switchMode(_ id: String) {
        switch id {
        case "input":
            translation.open(.input, from: nil, menuAnchor: nil)
        case "clipboard":
            translation.open(.clipboard, from: nil, menuAnchor: nil)
        case "selection":
            translation.open(.selection, from: NSWorkspace.shared.frontmostApplication, menuAnchor: nil)
        default:
            break
        }
    }
}

private struct NativeTranslationEngineCard: View {
    let translation: TranslationController
    let entry: TranslationEnginePreference
    let host: NativeTranslationPanelController
    let style: WorkspacePanelStyle
    @State private var hovered = false

    private var theme: WorkspaceTheme { translation.settings.workspaceTheme }
    private var model: TranslationModel { translation.model }
    private var run: TranslationRun? { model.run(for: entry.id) }
    private var expanded: Bool { run.map(translation.isExpanded) == true }

    private var cardRadius: CGFloat {
        switch theme {
        case .native: 14
        case .paper: 0
        case .graphite: 4
        case .comic: 1
        case .pixel: 0
        case .geometry: 0
        case .collage: 2
        case .blueprint: 1
        case .deco: 1
        }
    }
    private var cardFill: Color { theme == .paper ? .clear : style.canvas }
    private var cardBorder: Color {
        switch theme {
        case .comic, .geometry: style.ink
        case .graphite: Color(nsColor: WorkspaceTheme.Palette.color(0x536079))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0x8bb0d4))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0xad955a))
        default: style.line
        }
    }
    private var cardBorderWidth: CGFloat {
        switch theme {
        case .deco: 2
        case .comic, .geometry: 1
        default: 1
        }
    }
    private var dividerColor: Color { cardBorder }

    private var leftAccentWidth: CGFloat? {
        guard expanded else { return nil }
        switch theme {
        case .graphite: return 3
        case .pixel: return 4
        case .geometry: return 5
        case .blueprint: return 3
        default: return nil
        }
    }

    private var headFill: Color {
        switch theme {
        case .graphite:
            return hovered && !expanded ? style.control : theme.rail
        case .pixel:
            return expanded ? theme.rail : hovered ? style.control : .clear
        case .comic:
            return expanded ? theme.chrome : hovered ? style.control : .clear
        case .collage:
            return expanded ? Color(nsColor: WorkspaceTheme.Palette.color(0xd8c4e9)) : hovered ? style.control : .clear
        case .deco:
            return expanded ? theme.rail : hovered ? style.control : .clear
        default:
            return hovered ? style.control : .clear
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cardRadius)
        VStack(spacing: 0) {
            Button {
                translation.toggleEngine(entry)
            } label: {
                headerLabel
            }
            .buttonStyle(.plain)
            .disabled(!model.canTranslate)
            .onHover { hovered = $0 }
            .accessibilityLabel(entry.title)
            .accessibilityValue(host.engineStatus(entry).isEmpty ? (expanded ? "已展开" : "已收起") : host.engineStatus(entry))
            .accessibilityAddTraits(expanded ? .isSelected : [])
            if expanded, let run {
                result(run)
                    .background(theme == .paper ? theme.canvas.opacity(0.35) : .clear)
            }
        }
        .background(cardFill)
        .clipShape(shape)
        .overlay {
            if theme == .paper {
                VStack(spacing: 0) {
                    Rectangle().fill(style.line).frame(height: 1)
                    Spacer(minLength: 0)
                    Rectangle().fill(style.line).frame(height: 1)
                }
            } else {
                shape.strokeBorder(cardBorder, lineWidth: cardBorderWidth)
            }
        }
    }

    private var headerLabel: some View {
        HStack(spacing: 8) {
            engineIcon
            Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).help(entry.title)
            Spacer(minLength: 0)
            Text(host.engineStatus(entry))
                .font(.system(size: 10, design: statusFontDesign))
                .foregroundStyle(style.muted)
                .lineLimit(1)
            Image(systemName: expanded ? "chevron.down" : "arrow.up.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(style.ink)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(headFill)
        .overlay(alignment: .leading) {
            if let leftAccentWidth {
                Rectangle().fill(style.accent).frame(width: leftAccentWidth)
            }
        }
        .overlay(alignment: .bottom) {
            if theme == .deco && expanded {
                Rectangle().fill(Color(nsColor: WorkspaceTheme.Palette.color(0xad955a))).frame(height: 1)
            }
        }
        .contentShape(Rectangle())
    }

    private var statusFontDesign: Font.Design {
        [.pixel, .blueprint].contains(theme) ? .monospaced : .default
    }

    private var engineIcon: some View {
        let fill: Color = switch theme {
        case .pixel, .graphite, .blueprint, .deco: theme.rail
        case .comic: style.canvas
        default: theme.selection
        }
        let shape = engineIconShape
        return Text(host.engineTag(entry))
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(engineIconInk)
            .frame(width: 23, height: 23)
            .background(fill, in: shape)
            .overlay {
                if [.comic, .deco, .blueprint].contains(theme) {
                    shape.strokeBorder(theme == .deco ? style.line : (theme == .blueprint ? Color(nsColor: WorkspaceTheme.Palette.color(0x92b3d2)) : style.ink),
                                       style: StrokeStyle(lineWidth: theme == .deco ? 2 : 1,
                                                          dash: theme == .blueprint ? [3, 2] : []))
                }
            }
            .rotationEffect(.degrees(theme == .comic ? -4 : 0))
            .accessibilityHidden(true)
    }

    private var engineIconInk: Color {
        switch theme {
        case .comic: style.ink
        case .blueprint: style.muted
        default: style.accent
        }
    }

    private var engineIconShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: engineIconRadius)
    }

    private var engineIconRadius: CGFloat {
        switch theme {
        case .native: 11
        case .paper: 5
        case .graphite: 3
        case .comic: 1
        case .pixel: 0
        case .geometry: 5
        case .collage: 2
        case .blueprint: 1
        case .deco: 11
        }
    }

    @ViewBuilder private func result(_ run: TranslationRun) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch run.state {
            case .running:
                Text(entry.engine == .youdao ? "正在查询…" : "正在翻译…")
                    .font(.system(size: 13))
                    .padding(.bottom, 8)
                    .accessibilityLabel(entry.engine == .youdao ? "正在查询" : "正在翻译")
            case .failure(let message):
                Text(message)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.bottom, 8)
                Button {
                    translation.translate(entry.id)
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TranslationControlButtonStyle())
            case .success(let output):
                if let dictionary = output.dictionary {
                    dictionaryView(dictionary)
                } else {
                    Text(output.text)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.bottom, 8)
                }
                if let copyError = model.copyErrors[entry.id] {
                    Text(copyError)
                        .font(.system(size: 11))
                        .foregroundStyle(style.muted)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                HStack(spacing: 7) {
                    Button {
                        translation.copy(entry.id)
                    } label: {
                        Label(model.copiedEngines.contains(entry.id) ? "已复制" : "复制译文",
                              systemImage: model.copiedEngines.contains(entry.id) ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(TranslationControlButtonStyle())
                    Button {
                        translation.translate(entry.id)
                    } label: {
                        Label("重新翻译", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(TranslationControlButtonStyle())
                }
            }
        }
        .padding(.top, 9)
        .padding(.horizontal, 11)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(dividerColor).frame(height: 1)
        }
        .overlay(alignment: .leading) {
            if theme == .paper {
                Rectangle().fill(style.line).frame(width: 2)
            }
        }
    }

    private func dictionaryView(_ dictionary: TranslationDictionaryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                dictionaryHeader(dictionary, stacked: false).fixedSize(horizontal: true, vertical: false)
                dictionaryHeader(dictionary, stacked: true)
            }
            ForEach(Array(dictionary.definitions.enumerated()), id: \.offset) { _, definition in
                Text(definition)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            ForEach(Array(dictionary.forms.enumerated()), id: \.offset) { _, item in
                dictionaryDetail(item)
            }
            ForEach(Array(dictionary.phrases.enumerated()), id: \.offset) { _, item in
                dictionaryDetail(item)
            }
        }
    }

    private func dictionaryHeader(_ dictionary: TranslationDictionaryEntry, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                             : AnyLayout(HStackLayout(spacing: 7))
        return layout {
            Text(dictionary.word)
                .font(.system(size: 22, weight: .bold))
                .kerning(-0.66)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(dictionary.pronunciation.enumerated()), id: \.offset) { _, pronunciation in
                Button {
                    translation.pronounce(dictionary.word, language: pronunciation.language)
                } label: {
                    Text("\(pronunciation.label) \(pronunciation.phonetic)")
                }
                .buttonStyle(TranslationControlButtonStyle(mono: true))
                .help(pronunciation.phonetic)
                .accessibilityLabel("朗读 \(dictionary.word) \(pronunciation.label)")
            }
            if !stacked { Spacer(minLength: 0) }
            Button {
                translation.lookUp(dictionary.word, engine: entry.id)
            } label: {
                Text("查词")
            }
            .buttonStyle(TranslationControlButtonStyle())
        }
    }

    private func dictionaryDetail(_ item: TranslationDictionaryEntry.Detail) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(item.label).fontWeight(.bold)
            Text(item.text)
        }
        .font(.system(size: 12))
        .foregroundStyle(style.muted)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}

private struct TranslationControlButtonStyle: ButtonStyle {
    enum Kind { case mini, select }
    var kind: Kind = .mini
    var prominent = false
    var selected = false
    var mono = false
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    private var active: Bool { prominent || selected }
    private var onAccent: Color { theme.palette.map { Color(nsColor: $0.onAccent) } ?? .white }
    private var radius: CGFloat {
        switch theme {
        case .native: 999
        case .paper: 2
        case .graphite: 4
        case .comic: 1
        case .pixel: 0
        case .geometry: 0
        case .collage: 2
        case .blueprint: 1
        case .deco: 1
        }
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius) }
    private var borderColor: Color {
        if active { return theme.accent }
        if [.comic, .geometry].contains(theme) { return theme.ink }
        if theme == .deco { return theme.line }
        return theme.line
    }
    private var borderWidth: CGFloat {
        theme == .deco ? 2 : 1
    }

    func makeBody(configuration: Configuration) -> some View {
        let background: Color = active ? theme.accent : (hovered || configuration.isPressed ? theme.selection : theme.canvas)
        return configuration.label
            .font(.system(size: 12,
                          weight: active || theme == .comic ? .semibold : .medium,
                          design: mono ? .monospaced : .default))
            .lineLimit(mono ? nil : 1)
            .foregroundStyle(active ? onAccent : theme.ink)
            .padding(.horizontal, kind == .select ? 9 : 8)
            .frame(minWidth: kind == .select ? 94 : nil,
                   minHeight: kind == .select ? 32 : 28,
                   alignment: kind == .select ? .leading : .center)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(borderColor,
                                   style: StrokeStyle(lineWidth: borderWidth,
                                                      dash: theme == .blueprint ? [3, 2] : []))
            }
            .overlay {
                if theme == .comic || theme == .collage {
                    shape.strokeBorder(theme == .comic ? theme.ink : Color(nsColor: WorkspaceTheme.Palette.color(0xbca686)),
                                       lineWidth: 1).offset(x: 1.5, y: 1.5)
                }
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.54)
            .onHover { hovered = $0 }
    }
}

// MARK: - Source editor

struct NativeTranslationSourceEditor: NSViewRepresentable {
    let text: String
    let entryID: UUID
    let ink: NSColor
    let accent: NSColor
    let placeholderColor: NSColor
    let onRegister: (NSTextView) -> Void
    let onTextChange: (String) -> Bool
    let onLimitChange: (Bool) -> Void
    let onComposingChange: (Bool) -> Void
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TranslationEditorScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let textView = NativeTranslationTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 73))
        textView.minSize = NSSize(width: 0, height: 73)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 5
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.delegate = context.coordinator
        textView.onCompositionChange = { [weak coordinator = context.coordinator] composing in
            coordinator?.compositionChanged(composing)
        }
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.focusChanged(focused)
        }
        textView.setAccessibilityLabel("原文")
        scroll.documentView = textView
        context.coordinator.attach(textView)
        context.coordinator.apply(text: text, entryID: entryID, ink: ink, accent: accent,
                                  placeholderColor: placeholderColor, force: true)
        onRegister(textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(text: text, entryID: entryID, ink: ink, accent: accent,
                                  placeholderColor: placeholderColor, force: false)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeTranslationSourceEditor
        private weak var textView: NSTextView?
        private var knownModelText = ""
        private var entryID: UUID?
        private var composing = false
        private var updating = false
        private let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange,
                      replacementString replacement: String?) -> Bool {
            guard !updating, let replacement else { return true }
            let limit = HistoryLimits.maximumItemBytes
            let fits = replacement.utf8.count <= limit &&
                (view.string as NSString).replacingCharacters(in: range, with: replacement).utf8.count <= limit
            parent.onLimitChange(!fits)
            return fits
        }

        init(parent: NativeTranslationSourceEditor) {
            self.parent = parent
        }

        func attach(_ textView: NSTextView) {
            self.textView = textView
        }

        func apply(text: String, entryID: UUID, ink: NSColor, accent: NSColor,
                   placeholderColor: NSColor, force: Bool) {
            guard let textView else { return }
            textView.textColor = ink
            textView.font = .systemFont(ofSize: 13)
            textView.insertionPointColor = accent
            if let themed = textView as? NativeTranslationTextView {
                themed.placeholderColor = placeholderColor
                themed.needsDisplay = true
            }
            if entryID != self.entryID {
                self.entryID = entryID
                undo.removeAllActions()
                if composing {
                    composing = false
                    parent.onComposingChange(false)
                }
                knownModelText = text
                replaceText(in: textView, with: text)
                return
            }
            if force {
                knownModelText = text
                replaceText(in: textView, with: text)
                return
            }
            guard !composing, text != knownModelText else { return }
            knownModelText = text
            replaceText(in: textView, with: text)
        }

        private func replaceText(in textView: NSTextView, with text: String) {
            guard textView.string != text else { return }
            updating = true
            if textView.hasMarkedText() { textView.unmarkText() }
            undo.removeAllActions()
            textView.string = text
            updating = false
            textView.needsDisplay = true
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: length, length: 0))
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let textView else { return }
            let composingNow = textView.hasMarkedText()
            if composingNow != composing {
                composing = composingNow
                parent.onComposingChange(composingNow)
            }
            if !composingNow { commit(textView) }
            textView.needsDisplay = true
        }

        func compositionChanged(_ composing: Bool) {
            guard composing != self.composing else { return }
            self.composing = composing
            parent.onComposingChange(composing)
            if !composing, let textView { commit(textView) }
        }

        private func commit(_ textView: NSTextView) {
            guard !updating, !textView.hasMarkedText() else { return }
            let text = textView.string
            if parent.onTextChange(text) {
                knownModelText = text
                parent.onLimitChange(false)
            } else {
                replaceText(in: textView, with: knownModelText)
                parent.onLimitChange(true)
            }
        }

        func focusChanged(_ focused: Bool) {
            parent.onFocusChange(focused)
        }
    }
}

private final class TranslationEditorScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let textView = documentView as? NSTextView else { return }
        if textView.minSize.height != contentSize.height {
            textView.minSize = NSSize(width: 0, height: contentSize.height)
        }
        if abs(textView.frame.width - contentSize.width) > 0.5 {
            var frame = textView.frame
            frame.size.width = contentSize.width
            textView.frame = frame
        }
        if textView.frame.height < contentSize.height {
            var frame = textView.frame
            frame.size.height = contentSize.height
            textView.frame = frame
        }
    }
}

final class NativeTranslationTextView: NSTextView {
    var placeholder = "输入原文"
    var placeholderColor: NSColor = .placeholderTextColor
    var onCompositionChange: ((Bool) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    func cancelComposition(restoring text: String) {
        string = text
        inputContext?.discardMarkedText()
        unmarkText()
        undoManager?.removeAllActions()
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onFocusChange?(true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onFocusChange?(false) }
        return result
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onCompositionChange?(hasMarkedText())
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        onCompositionChange?(false)
        needsDisplay = true
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onCompositionChange?(hasMarkedText())
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: placeholderColor,
        ]
        let padding = textContainer?.lineFragmentPadding ?? 5
        let origin = NSPoint(x: textContainerInset.width + padding, y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}


/// 保留系统 Apple 翻译的 `translationTask`，界面只负责展示状态和结果。
struct TranslationAppleSessionHost: View {
    @Bindable var model: TranslationModel

    var body: some View {
        Group {
            if let run = model.run(for: .builtIn(.apple)), run.isRunning {
                Color.clear
                    .frame(width: 1, height: 1)
                    .translationTask(
                        source: run.job.source,
                        target: run.job.target,
                        action: Self.translate(run.job, model: model)
                    )
                    .id(run.job.id)
                    .accessibilityHidden(true)
            }
        }
    }

    private nonisolated static func translate(_ job: TranslationJob, model: TranslationModel) -> @Sendable (TranslationSession) async -> Void {
        { session in
            guard !Task.isCancelled, await model.run(for: job.engineID)?.job == job else { return }
            do {
                let response = try await session.translate(job.text)
                await model.complete(job, output: TranslationOutput(text: response.targetText))
            } catch {
                await model.fail(job, error: error)
            }
        }
    }
}
