import SwiftUI

struct NativeSettingsView: View {
    let model: NativeSettingsController
    private var controller: AppController { model.controller }
    private var theme: WorkspaceTheme { controller.settings.workspaceTheme }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency)
    }

    private var headerInk: Color {
        [.geometry, .deco].contains(theme) ? theme.chromeInk : style.ink
    }

    private var dangerColor: Color {
        switch theme {
        case .graphite: Color(nsColor: WorkspaceTheme.Palette.color(0xffb3b2))
        case .pixel: Color(nsColor: WorkspaceTheme.Palette.color(0xffadc7))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0xffb8ae))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0xffb3a2))
        default: Color(nsColor: .systemRed)
        }
    }

    private var successColor: Color {
        switch theme {
        case .graphite: Color(nsColor: WorkspaceTheme.Palette.color(0x99d8ad))
        case .pixel: Color(nsColor: WorkspaceTheme.Palette.color(0xa1edcc))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0xb2eac9))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0xbfddb7))
        case .native: Color(nsColor: WorkspaceTheme.Palette.color(0x236448))
        default: style.accent
        }
    }

    private var groupRadius: CGFloat {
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

    private var groupBorderWidth: CGFloat {
        switch theme {
        case .comic: 2
        case .geometry, .deco: 1.5
        default: 1
        }
    }

    private var groupBorderColor: Color {
        theme == .comic || theme == .geometry ? style.ink : style.line
    }

    private let settingsTabs: [(page: SettingsPage, title: String, symbol: String)] = [
        (.general, "通用", "gearshape"),
        (.history, "剪贴板历史", "doc.on.clipboard"),
        (.capture, "屏幕捕获", "crop"),
        (.translate, "翻译", "character.bubble"),
        (.appearance, "外观", "slider.horizontal.3"),
    ]

    private let annotationPages: [(page: SettingsPage, title: String)] = [
        (.annotationGeneral, "通用"),
        (.tools, "工具栏"),
        (.style, "默认样式"),
        (.behavior, "工具行为"),
        (.palette, "色板"),
        (.shortcuts, "快捷键"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 144)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(style.line).frame(width: theme == .comic ? 2 : 1).allowsHitTesting(false)
                    }
                rightPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let notice = controller.store.notice { noticeBar(notice) }
        }
        .font(.system(size: 13))
        .foregroundStyle(style.ink)
        .background(style.canvas)
        .workspaceTheme(theme)
        .ignoresSafeArea()
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "gearshape")
            Text("设置").font(.system(size: 13, weight: .bold))
            Spacer()
            Button {
                model.returnToLibrary()
            } label: {
                Label("返回内容库", systemImage: "chevron.left")
            }
            .buttonStyle(SettingsButtonStyle())
            .accessibilityLabel("返回内容库")
        }
        .foregroundStyle(headerInk)
        .padding(.horizontal, 13)
        .frame(height: theme == .graphite ? 43 : 49)
        .background(style.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme == .comic || theme == .geometry ? style.ink : style.line)
                .frame(height: theme == .comic || theme == .geometry ? 2 : 1)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(settingsTabs.enumerated()), id: \.offset) { _, tab in
                let selected = model.path(for: model.page).first == tab.page
                let selectedFill: Color = theme == .geometry ? style.ink : theme.selection
                let selectedInk: Color = theme == .geometry
                    ? Color(nsColor: WorkspaceTheme.Palette.color(0xffe274))
                    : theme == .comic ? style.ink : style.accent
                Button {
                    try? model.setSettingsTab(tab.page)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: tab.symbol).frame(width: 17)
                        Text(tab.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13, weight: selected && theme == .geometry ? .bold : .regular))
                    .foregroundStyle(selected ? selectedInk : style.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .background(selected ? selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: railRadius))
                    .overlay {
                        if selected && theme == .paper {
                            Rectangle().fill(style.accent).frame(width: 2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .background(theme.rail)
    }

    private var railRadius: CGFloat {
        switch theme {
        case .native: 999
        case .paper, .geometry: 0
        case .graphite: 3
        case .comic, .pixel, .blueprint, .deco: 1
        case .collage: 2
        }
    }

    @ViewBuilder private var rightPane: some View {
        if model.page.parent != nil {
            VStack(spacing: 0) {
                breadcrumb
                if let editor = model.editor {
                    editorView(editor)
                } else {
                    pageScroll
                }
            }
        } else {
            pageScroll
        }
    }

    private var breadcrumb: some View {
        let path = model.path(for: model.page)
        return HStack(spacing: 8) {
            Button {
                _ = model.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(SettingsButtonStyle(iconOnly: true))
            .accessibilityLabel("返回上一级")
            ForEach(Array(path.enumerated()), id: \.offset) { index, item in
                if index > 0 { Text("/").foregroundStyle(style.muted) }
                if index == path.count - 1 {
                    Text(model.title(for: item)).fontWeight(.bold).lineLimit(1)
                } else {
                    Button(model.title(for: item)) {
                        try? model.setSettingsTab(item)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(style.accent)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.leading, 14)
        .padding(.trailing, 21)
        .padding(.top, 8)
    }

    private var pageScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.page.parent == nil {
                    Text(model.title(for: model.page))
                        .font(pageTitleFont)
                        .padding(.bottom, 10)
                }
                if let error = model.errorMessage {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(dangerColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                        .accessibilityLabel(error)
                }
                pageContent
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 21)
            .padding(.top, model.page.parent == nil ? 19 : 10)
            .padding(.bottom, 19)
        }
    }

    private var pageTitleFont: Font {
        switch theme {
        case .paper, .collage, .deco: .system(size: 18, weight: .bold, design: .serif)
        case .pixel, .blueprint: .system(size: 18, weight: .bold, design: .monospaced)
        case .comic, .geometry: .system(size: 18, weight: .black)
        default: .system(size: 18, weight: .semibold)
        }
    }

    private func noticeBar(_ notice: LibraryNotice) -> some View {
        HStack(spacing: 9) {
            Text(notice.message)
                .font(.system(size: 11))
                .foregroundStyle(notice.level == .success ? successColor : dangerColor)
                .lineLimit(2)
                .help(notice.message)
            Spacer(minLength: 0)
            Button("关闭提示", systemImage: "xmark") {
                if controller.store.notice?.id == notice.id { controller.store.clearNotice() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(style.muted)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 34)
        .background(theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(style.line).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Pages

    @ViewBuilder private var pageContent: some View {
        switch model.page {
        case .general: generalContent
        case .history: historyContent
        case .capture: captureContent
        case .translate: translateContent
        case .appearance: appearanceContent
        case .annotation: annotationDirectory
        case .annotationGeneral, .behavior, .tools, .palette, .shortcuts, .style: annotationContent
        case .engines: enginesContent
        case .engineDetail: engineDetailContent
        case .addModel, .editModel, .credentials: EmptyView()
        }
    }

    private var generalContent: some View {
        settingGroup {
            formRow("登录时启动", last: false) {
                toggleControl(title: "登录时启动", value: controller.loginItems.enabled) { model.setLogin($0) }
            }
            if controller.loginItems.needsApproval {
                formRow("系统授权", last: false) {
                    Button("在系统设置中允许启动…") { model.openLoginSettings() }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            if let error = controller.loginItems.error {
                formRow("登录启动", last: false) {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(dangerColor)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            formRow("快捷面板", last: false) { shortcutControl(.quickPanel) }
            formRow("自动固定快捷面板", hint: "在快捷面板中新建或打开便签时自动固定。", last: false) {
                toggleControl(title: "自动固定快捷面板", value: controller.settings.autoPinNotes) { model.setAutoPinNotes($0) }
            }
            formRow("资料库存储", hint: "~/Library/Application Support/ZaFe/", last: true) {
                Button("在 Finder 中显示") { model.revealLibrary() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private var historyContent: some View {
        let clipboard = controller.clipboard.state
        let stats = controller.store.imageOCR.stats
        return settingGroup {
            formRow("剪贴板访问", last: false) {
                if clipboard == .running {
                    chip("记录中")
                } else {
                    HStack(spacing: 7) {
                        Button(clipboard == .needsConsent ? "开启记录" : "重试") { model.resumeClipboard() }
                            .buttonStyle(SettingsButtonStyle())
                        Button("系统设置") { model.openClipboardSettings() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
            }
            formRow("保留天数", last: false) {
                themedField(text: Binding(get: { model.historyDaysDraft }, set: { model.historyDaysDraft = $0 }),
                            width: 70, label: "保留天数")
            }
            formRow("最多条目", last: false) {
                themedField(text: Binding(get: { model.historyCountDraft }, set: { model.historyCountDraft = $0 }),
                            width: 70, label: "最多条目")
            }
            formRow("容量上限（MB）", last: false) {
                themedField(text: Binding(get: { model.historyMegabytesDraft }, set: { model.historyMegabytesDraft = $0 }),
                            width: 70, label: "容量上限（MB）")
            }
            formRow("保留规则", hint: "收藏与主动保存的条目长期保留。", last: false) {
                Button("应用") { Task { await model.applyHistoryDrafts() } }
                    .buttonStyle(SettingsButtonStyle())
            }
            formRow("自动识别图片文字", hint: "仅在本机识别新增图片。文字随图片保存，额外占用磁盘空间。关闭后保留已有索引。", last: false) {
                toggleControl(title: "自动识别图片文字", value: controller.settings.automaticImageOCR) { model.setAutomaticImageOCR($0) }
            }
            formRow("图片文字搜索",
                    hint: "已识别 \(stats.ready) · 无文字 \(stats.empty) · 未识别 \(stats.missing) · 失败 \(stats.failed) · 队列 \(stats.pending)",
                    last: false) {
                Button(stats.paused ? "继续" : "暂停") { model.togglePauseImages() }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(!stats.paused && stats.pending == 0)
            }
            HStack(spacing: 6) {
                Button("补识别历史图片") { model.requestBackfillImages(failed: false) }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(stats.missing == 0)
                Button("重试失败项") { model.requestBackfillImages(failed: true) }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(stats.failed == 0)
                Button("关闭并清除索引…") { model.requestClearImageIndex() }
                    .buttonStyle(SettingsButtonStyle(destructive: true))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
    }

    private var captureContent: some View {
        settingGroup {
            formRow("桌面悬浮球", last: false) {
                toggleControl(title: "桌面悬浮球", value: controller.settings.desktopFloatingBallEnabled) {
                    model.setDesktopFloatingBall($0)
                }
            }
            formRow("智能选区", hint: "识别界面元素需要辅助功能权限", last: false) {
                toggleControl(title: "智能选区", value: controller.settings.smartSelectionEnabled) {
                    model.setSmartSelection($0)
                }
            }
            formRow("开始截图", last: false) { shortcutControl(.screenshot) }
            formRow("剪贴板贴图", last: false) { shortcutControl(.pinClipboard) }
            formRow("恢复最近贴图", last: false) { shortcutControl(.restorePin) }
            formRow("按住显示全部贴图", last: false) { shortcutControl(.peekPins) }
            destinationRow("截图标注设置", hint: nil, last: false) {
                model.navigate(.annotation)
            }
            formRow("系统授权", last: true) {
                Button("管理权限") { model.openAccessibilitySettings() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private var translateContent: some View {
        settingGroup {
            destinationRow("翻译引擎管理", hint: translationSummary, last: false) {
                model.navigate(.engines)
            }
            formRow("输入翻译", last: false) { shortcutControl(.translateInput) }
            formRow("剪贴板翻译", last: false) { shortcutControl(.translateClipboard) }
            formRow("划词翻译", last: false) { shortcutControl(.translateSelection) }
            formRow("划词翻译授权", last: true) {
                Button("系统设置…") { model.openAccessibilitySettings() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private var translationSummary: String {
        let enabled = controller.settings.enabledTranslationEntries
        return enabled.isEmpty ? "未启用" : enabled.map(\.shortTitle).joined(separator: "、")
    }

    private var appearanceContent: some View {
        settingGroup {
            formRow("内容库布局", last: false) {
                ThemedMenu(
                    options: WorkspaceLayout.allCases.map { ($0.rawValue, $0.title) },
                    selected: controller.settings.workspaceLayout.rawValue,
                    label: "内容库布局"
                ) { value in
                    if let layout = WorkspaceLayout(rawValue: value) { model.setLayout(layout) }
                }
            }
            formRow("窗口主题", last: true) {
                ThemedMenu(
                    options: WorkspaceTheme.allCases.map { ($0.rawValue, $0.title) },
                    selected: controller.settings.workspaceTheme.rawValue,
                    label: "窗口主题"
                ) { value in
                    if let workspaceTheme = WorkspaceTheme(rawValue: value) { model.setTheme(workspaceTheme) }
                }
            }
        }
    }

    private var annotationDirectory: some View {
        settingGroup {
            ForEach(Array(annotationPages.enumerated()), id: \.offset) { index, item in
                destinationRow(item.title, hint: nil, last: index == annotationPages.count - 1) {
                    model.navigate(item.page)
                }
            }
        }
    }

    @ViewBuilder private var annotationContent: some View {
        let rows = model.annotationRows
        if rows.isEmpty {
            settingGroup {
                Text("没有可配置的标注选项")
                    .font(.system(size: 12))
                    .foregroundStyle(style.muted)
                    .padding(12)
            }
        } else {
            settingGroup {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    annotationRow(row, last: index == rows.count - 1)
                }
            }
        }
    }

    @ViewBuilder private func annotationRow(_ row: CaptureAnnotationSettings.Row, last: Bool) -> some View {
        switch row.kind {
        case "toggle":
            formRow(row.title, symbol: row.tool?.icon, last: last) {
                toggleControl(title: row.title, value: row.value == "true") { enabled in
                    model.applyAnnotation(row.title, value: String(enabled))
                }
            }
        case "menu":
            formRow(row.title, last: last) {
                ThemedMenu(
                    options: row.items.enumerated().map { (String($0.offset), $0.element) },
                    selected: row.value,
                    label: row.title
                ) { value in
                    model.applyAnnotation(row.title, value: value)
                }
            }
        case "number":
            formRow(row.title, last: last) {
                AnnotationFieldRow(value: row.value, width: 70, label: row.title) { value in
                    model.applyAnnotation(row.title, value: value)
                }
            }
        case "field":
            VStack(alignment: .leading, spacing: 6) {
                Text(row.title).font(.system(size: 13, weight: .semibold))
                AnnotationFieldRow(value: row.value, width: nil, label: row.title) { value in
                    model.applyAnnotation(row.title, value: value)
                }
            }
            .padding(10)
        case "button":
            HStack {
                Button(row.title) { model.applyAnnotation(row.title, value: "") }
                    .buttonStyle(SettingsButtonStyle())
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 45)
            .overlay(alignment: .bottom) {
                if !last { Rectangle().fill(style.line).frame(height: 1) }
            }
        case "label":
            HStack {
                Text(row.title).font(.system(size: 11)).foregroundStyle(style.muted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if !last { Rectangle().fill(style.line).frame(height: 1) }
            }
        default:
            EmptyView()
        }
    }

    private var enginesContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("按翻译优先级排列").font(.system(size: 12)).foregroundStyle(style.muted)
                Spacer(minLength: 0)
                Button("添加模型", systemImage: "plus") { model.beginAddModel() }
                    .buttonStyle(SettingsButtonStyle(prominent: true))
            }
            .padding(.bottom, 14)
            let entries = model.engineEntries
            if entries.isEmpty {
                settingGroup {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles").font(.system(size: 24)).foregroundStyle(style.muted)
                        Text("没有可管理的翻译引擎").font(.system(size: 13, weight: .semibold))
                        Button("添加模型…", systemImage: "plus") { model.beginAddModel() }
                            .buttonStyle(SettingsButtonStyle(prominent: true))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                }
            } else {
                settingGroup {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        engineEntryRow(entry, index: index, last: index == entries.count - 1)
                    }
                }
            }
        }
    }

    private func engineEntryRow(_ entry: TranslationEnginePreference, index: Int, last: Bool) -> some View {
        let available = model.engineIsAvailable(entry)
        let stateLabel = model.engineEnabledLabel(entry)
        return Button {
            model.openEngine(entry.id)
        } label: {
            HStack(spacing: 12) {
                Text("\(index + 1)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(style.muted)
                    .frame(width: 20, alignment: .center)
                engineIcon(model.engineTag(entry), size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(model.engineStatus(entry)).font(.system(size: 11)).foregroundStyle(style.muted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(stateLabel)
                    .font(.system(size: 11, weight: entry.enabled && available ? .semibold : .regular))
                    .foregroundStyle(entry.enabled ? (available ? style.accent : dangerColor) : style.muted)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(style.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(DestinationRowButtonStyle())
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(style.line).frame(height: 1) }
        }
        .accessibilityLabel("\(entry.title)，\(model.engineStatus(entry))，\(stateLabel)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var engineDetailContent: some View {
        if let entry = model.activeEntry {
            let entries = model.engineEntries
            let index = entries.firstIndex { $0.id == entry.id } ?? 0
            let hasModelRows = entry.configuration != nil
            let hasCredentialRows = entry.engine == .youdao || entry.engine == .deepL
            VStack(alignment: .leading, spacing: 0) {
                settingGroup {
                    formRow("在浮窗中显示", last: false) {
                        toggleControl(title: "启用 \(entry.title)", value: entry.enabled) { enabled in
                            try? model.setEngineEnabled(entry.id, enabled: enabled)
                        }
                    }
                    formRow("优先级", hint: "优先使用排序靠前的可用引擎", last: !hasModelRows && !hasCredentialRows) {
                        HStack(spacing: 7) {
                            Button("上移") { try? model.moveEngine(entry.id, up: true) }
                                .buttonStyle(SettingsButtonStyle())
                                .disabled(index == 0)
                            Button("下移") { try? model.moveEngine(entry.id, up: false) }
                                .buttonStyle(SettingsButtonStyle())
                                .disabled(index == entries.count - 1)
                        }
                    }
                    if let configuration = entry.configuration {
                        formRow("协议", last: false) { chip(configuration.apiProtocol.title) }
                        formRow("服务地址", last: false) {
                            Text(configuration.address)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(style.ink)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        formRow("模型 ID", last: !hasCredentialRows) {
                            Text(configuration.model)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(style.ink)
                                .textSelection(.enabled)
                        }
                    }
                    if hasCredentialRows {
                        formRow("官方 API", last: false) {
                            toggleControl(title: "使用官方 API", value: model.engineUsesOfficialAPI(entry)) { enabled in
                                try? model.setOfficialAPI(entry.id, enabled: enabled)
                            }
                        }
                        formRow("服务凭据", hint: model.engineIsConfigured(entry) ? "已保存" : "尚未设置", last: true) {
                            Button("配置…") { try? model.beginCredentials(entry.id) }
                                .buttonStyle(SettingsButtonStyle())
                        }
                    }
                }
                if hasModelRows {
                    HStack(spacing: 7) {
                        Button("编辑模型…") { try? model.beginEditModel(entry.id) }
                            .buttonStyle(SettingsButtonStyle())
                        Button("删除模型…") { model.requestDeleteModel(entry.id) }
                            .buttonStyle(SettingsButtonStyle(destructive: true))
                        Spacer(minLength: 0)
                    }
                }
            }
        } else {
            Text("找不到对应的引擎")
                .font(.system(size: 12))
                .foregroundStyle(style.muted)
        }
    }

    @ViewBuilder private func editorView(_ editor: NativeSettingsController.Editor) -> some View {
        switch editor {
        case .addModel(let configuration):
            TranslationModelEditor(
                configuration: configuration,
                isNew: true,
                save: { draft, key in try model.saveModel(draft, key: key) },
                delete: {},
                cancelNew: { model.finishEditing() },
                changed: { model.editorChanged($0) }
            )
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 20)
        case .editModel(let id):
            if let configuration = model.engineEntries.first(where: { $0.id == id })?.configuration {
                TranslationModelEditor(
                    configuration: configuration,
                    isNew: false,
                    save: { draft, key in try model.saveModel(draft, key: key) },
                    delete: { try model.deleteModelFromEditor(configuration.id) },
                    cancelNew: { model.finishEditing() },
                    changed: { model.editorChanged($0) }
                )
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 20)
            } else {
                Text("找不到对应的模型配置")
                    .font(.system(size: 12))
                    .foregroundStyle(style.muted)
                    .padding(20)
            }
        case .credentials(let engine):
            TranslationEngineDetail(engine: engine, settings: controller.settings) {
                model.editorChanged($0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Rows and controls

    private func settingGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(theme == .paper ? Color.clear : theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: groupRadius))
            .overlay {
                RoundedRectangle(cornerRadius: groupRadius)
                    .strokeBorder(groupBorderColor, lineWidth: groupBorderWidth)
                    .allowsHitTesting(false)
            }
            .padding(.bottom, 14)
    }

    private func formRow<Control: View>(
        _ title: String,
        hint: String? = nil,
        symbol: String? = nil,
        last: Bool = true,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(style.muted)
                    }
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
                if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(style.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 45)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(style.line).frame(height: 1) }
        }
    }

    private func destinationRow(
        _ title: String,
        hint: String?,
        last: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    if let hint, !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(style.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(style.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 45)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DestinationRowButtonStyle())
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(style.line).frame(height: 1) }
        }
        .accessibilityLabel(hint.map { "\(title)，\($0)" } ?? title)
    }

    private func toggleControl(title: String, value: Bool, action: @escaping (Bool) -> Void) -> some View {
        Toggle("", isOn: Binding(get: { value }, set: { action($0) }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .tint(style.accent)
            .accessibilityLabel(title)
    }

    private func shortcutControl(_ action: HotKeyAction) -> some View {
        let label = model.recordingAction == action ? "请按快捷键…" : controller.settings.shortcut(for: action).label
        return Button(label) {
            model.beginRecording(action)
        }
        .font(.system(size: 12, design: .monospaced))
        .buttonStyle(SettingsButtonStyle())
        .accessibilityLabel("录制\(action.title)快捷键，当前 \(label)")
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(style.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(style.control, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(style.line, lineWidth: 1) }
    }

    private func themedField(text: Binding<String>, width: CGFloat?, label: String) -> some View {
        TextField("", text: text)
            .labelsHidden()
            .modifier(SettingsFieldStyle(width: width))
            .accessibilityLabel(label)
    }

    private func engineIcon(_ tag: String, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme == .native ? 11 : theme == .deco ? size / 2 : max(1, theme.buttonRadius))
        return Text(tag)
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(theme == .comic ? style.ink : style.accent)
            .frame(width: size, height: size)
            .background(theme == .pixel || theme == .graphite ? theme.rail : theme.selection, in: shape)
            .overlay {
                if theme == .comic || theme == .deco || theme == .blueprint {
                    shape.strokeBorder(theme == .deco ? style.accent : style.line,
                                       style: StrokeStyle(lineWidth: theme == .deco ? 2 : 1,
                                                          dash: theme == .blueprint ? [3, 2] : []))
                }
            }
            .rotationEffect(.degrees(theme == .comic ? -4 : 0))
            .accessibilityHidden(true)
    }
}

private struct AnnotationFieldRow: View {
    let value: String
    let width: CGFloat?
    let label: String
    let onCommit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(value: String, width: CGFloat?, label: String, onCommit: @escaping (String) -> Void) {
        self.value = value
        self.width = width
        self.label = label
        self.onCommit = onCommit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField("", text: $text, axis: width == nil ? .vertical : .horizontal)
            .lineLimit(1...5)
            .labelsHidden()
            .focused($focused)
            .modifier(SettingsFieldStyle(width: width))
            .accessibilityLabel(label)
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onChange(of: value) { _, newValue in
                if !focused, text != newValue { text = newValue }
            }
    }

    private func commit() {
        if text != value { onCommit(text) }
    }
}

private struct ThemedMenu: View {
    let options: [(id: String, title: String)]
    let selected: String
    let label: String
    let onChange: (String) -> Void
    @Environment(\.workspaceTheme) private var theme

    private var selectedTitle: String {
        options.first { $0.id == selected }?.title ?? options.first?.title ?? ""
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: theme == .native ? 15 : max(2, theme.buttonRadius))
    }

    var body: some View {
        Menu {
            ForEach(options, id: \.id) { option in
                Button {
                    onChange(option.id)
                } label: {
                    if option.id == selected {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedTitle).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9))
            }
            .font(.system(size: 12))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 9)
            .frame(minWidth: 80, maxWidth: 190, minHeight: 30, alignment: .leading)
            .background(theme.canvas, in: shape)
            .overlay { shape.strokeBorder(theme.line, lineWidth: 1) }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
    }
}

private struct SettingsFieldStyle: ViewModifier {
    let width: CGFloat?
    @Environment(\.workspaceTheme) private var theme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: theme == .native ? 15 : max(2, theme.buttonRadius))
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 8)
            .modifier(FieldGeometry(width: width))
            .background(theme.canvas, in: shape)
            .overlay { shape.strokeBorder(theme.line, lineWidth: 1) }
    }
}

private struct FieldGeometry: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View {
        if let width {
            content.frame(width: width, height: 30)
        } else {
            content.frame(maxWidth: .infinity, minHeight: 30)
        }
    }
}

private struct SettingsButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    var iconOnly = false
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    private var dangerColor: Color {
        switch theme {
        case .graphite: Color(nsColor: WorkspaceTheme.Palette.color(0xffb3b2))
        case .pixel: Color(nsColor: WorkspaceTheme.Palette.color(0xffadc7))
        case .blueprint: Color(nsColor: WorkspaceTheme.Palette.color(0xffb8ae))
        case .deco: Color(nsColor: WorkspaceTheme.Palette.color(0xffb3a2))
        default: Color(nsColor: .systemRed)
        }
    }

    private var onAccent: Color {
        theme.palette.map { Color(nsColor: $0.onAccent) } ?? .white
    }

    private var shape: RoundedRectangle {
        if iconOnly {
            return RoundedRectangle(cornerRadius: theme == .geometry ? 15 : max(2, theme.buttonRadius))
        }
        return RoundedRectangle(cornerRadius: theme == .native ? 999 : max(2, theme.buttonRadius))
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressedOrHovered = configuration.isPressed || hovered
        let foreground: Color = destructive ? dangerColor : prominent ? onAccent : theme.ink
        let background: Color = prominent
            ? theme.accent
            : pressedOrHovered ? theme.selection : theme.canvas
        configuration.label
            .fixedSize(horizontal: true, vertical: false)
            .font(.system(size: 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, iconOnly ? 0 : 8)
            .frame(minWidth: iconOnly ? 28 : 30, minHeight: 28)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(prominent ? theme.accent : (theme == .comic ? theme.ink : theme.line),
                                   style: StrokeStyle(lineWidth: theme == .comic ? 1.5 : 1,
                                                      dash: theme == .blueprint ? [3, 2] : []))
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}

private struct DestinationRowButtonStyle: ButtonStyle {
    @Environment(\.workspaceTheme) private var theme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered || configuration.isPressed ? theme.selection.opacity(configuration.isPressed ? 1 : 0.7) : Color.clear)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onHover { hovered = $0 }
    }
}
