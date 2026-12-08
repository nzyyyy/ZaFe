import ApplicationServices
import SwiftUI
import Translation

enum TranslationLanguages {
    private static let youdaoLanguages = """
        af am ar az be bg bn bs ca ceb co cs cy da de el en eo es et eu fa fi fj fr fy ga gd gl gu ha haw he hi hr ht hu
        hy id ig is it ja jw ka kk km kn ko ku ky la lb lo lt lv mg mi mk ml mn mr ms mt mww my ne nl no ny otq pa pl
        ps pt ro ru sd si sk sl sm sn so sq sr-Cyrl sr-Latn st su sv sw ta te tg th tlh tl to tr ty uk ur uz vi xh yi
        yo yua yue zh-Hans zh-Hant zu
        """
    // DeepL's published text translation languages, with regional variants offered for targets.
    private static let deepLLanguages = """
        ace af an ar as ay az ba be bg bho bn br bs ca ceb ckb cs cy da de el en eo es et eu fa fi fr ga gl gn gom
        gu ha he hi hr ht hu id ig is it ja jv ka kk kmr ko ky la lb lmo ln lt lv mai mg mi mk ml mn mr ms mt
        my nb ne nl oc om pa pag pam pl prs ps pt qu ro ru sa scn sk sl sq sr st su sv sw ta te tg th tk tl tn tr
        ts tt uk ur uz vi wo xh yi yue zh-Hans zu
        """

    static func supported() async -> [Locale.Language] {
        let supported = await LanguageAvailability().supportedLanguages
        return sorted(Set(supported.map(identifier)))
    }

    static func choices(for engine: TranslationEngine, system: [Locale.Language], isTarget: Bool = true) -> [Locale.Language] {
        switch engine {
        case .apple, .online: system
        case .youdao: sorted(Set(youdaoLanguages.split(whereSeparator: \.isWhitespace).map(String.init)))
        case .deepL:
            sorted(Set((deepLLanguages + (isTarget ? " de-CH en-GB es-419 fr-CA pt-PT zh-Hant" : ""))
                .split(whereSeparator: \.isWhitespace).map(String.init)))
        }
    }

    static func choices(for engines: [TranslationEngine], system: [Locale.Language], isTarget: Bool = true) -> [Locale.Language] {
        let engines = engines.isEmpty ? [.apple] : engines
        var codes = Set<String>()
        for engine in engines {
            codes.formUnion(choices(for: engine, system: system, isTarget: isTarget).map(identifier))
        }
        return sorted(codes)
    }

    static func systemPreferences() -> TranslationLanguagePreferences {
        var languages: [Locale.Language] = []
        for identifier in Locale.preferredLanguages {
            let language = normalized(Locale.Language(identifier: identifier))
            if !languages.contains(where: { same($0, language) }) { languages.append(language) }
        }
        let english = Locale.Language(identifier: "en")
        let chinese = Locale.Language(identifier: "zh-Hans")
        let primary = languages.first ?? chinese
        var secondary = languages.dropFirst().first ?? (same(primary, english) ? chinese : english)
        if same(primary, secondary) { secondary = same(primary, english) ? chinese : english }
        return TranslationLanguagePreferences(primary: primary, secondary: secondary,
                                              preferred: languages.isEmpty ? [primary, secondary] : languages)
    }

    static func autoTarget(source: Locale.Language?, preferences: TranslationLanguagePreferences) -> Locale.Language {
        guard let source else { return preferences.primary }
        var target = preferences.primary
        if same(source, preferences.primary) { target = preferences.secondary }
        if same(target, source) {
            target = same(source, Locale.Language(identifier: "en"))
                ? Locale.Language(identifier: "zh-Hans")
                : Locale.Language(identifier: "en")
        }
        return target
    }

    private static func same(_ lhs: Locale.Language, _ rhs: Locale.Language) -> Bool {
        identifier(normalized(lhs)) == identifier(normalized(rhs))
    }

    /// Keeps the Chinese writing system while dropping redundant region components,
    /// so `en-CN` compares and resolves as plain English.
    private static func normalized(_ language: Locale.Language) -> Locale.Language {
        let identifier = identifier(language)
        if identifier.hasPrefix("zh-Hans") || identifier.hasPrefix("zh-Hant") {
            return Locale.Language(identifier: identifier)
        }
        if let code = language.languageCode?.identifier {
            return Locale.Language(identifier: code)
        }
        return Locale.Language(identifier: identifier)
    }

    private static func sorted(_ codes: Set<String>) -> [Locale.Language] {
        Set(codes.map { identifier(.init(identifier: $0)) }).map { Locale.Language(identifier: $0) }
            .sorted { label($0).localizedStandardCompare(label($1)) == .orderedAscending }
    }

    static func options(_ languages: [Locale.Language], including current: Locale.Language?) -> [Locale.Language] {
        guard let current, !languages.contains(current) else { return languages }
        return [current] + languages
    }

    static func label(_ language: Locale.Language) -> String {
        let code = identifier(language)
        switch code {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁体中文"
        default: return Locale(identifier: "zh-Hans").localizedString(forIdentifier: code) ?? code
        }
    }

    static func identifier(_ language: Locale.Language) -> String {
        if language.languageCode?.identifier == "zh",
           let script = Locale.Language(identifier: language.maximalIdentifier).script?.identifier {
            return "zh-\(script)"
        }
        return language.minimalIdentifier
    }
}

struct TranslationTargetPicker: View {
    @Binding var target: String
    let languages: [Locale.Language]
    var resolved: Locale.Language? = nil

    var body: some View {
        Picker("目标语言", selection: $target) {
            Text(automaticTitle).tag("auto")
            ForEach(options, id: \.self) { language in
                Text(TranslationLanguages.label(language)).tag(TranslationLanguages.identifier(language))
            }
        }.labelsHidden().accessibilityLabel("目标语言")
    }

    private var automaticTitle: String {
        guard let resolved else { return "自动" }
        return "自动 · \(TranslationLanguages.label(resolved))"
    }

    private var options: [Locale.Language] {
        let current = target == "auto" ? nil : Locale.Language(identifier: target)
        return TranslationLanguages.options(languages, including: current)
    }
}

struct TranslationSettingsSections: View {
    let controller: AppController
    @State private var languages: [Locale.Language] = []
    @State private var showEngineSettings = false
    @State private var accessibilityGranted = AXIsProcessTrusted()

    var body: some View {
        @Bindable var settings = controller.settings
        Section("翻译") {
            LabeledContent("目标语言") {
                TranslationTargetPicker(target: $settings.translationTarget,
                                        languages: TranslationLanguages.choices(
                                            for: settings.enabledTranslationEngines, system: languages))
            }
            LabeledContent("翻译引擎") {
                HStack(spacing: 8) {
                    Text(engineSummary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("管理…") { showEngineSettings = true }
                }
            }
        }
        .task { languages = await TranslationLanguages.supported() }
        .sheet(isPresented: $showEngineSettings) { TranslationEngineSettings(settings: settings) }

        Section("翻译快捷键") {
            ForEach(HotKeyAction.translationActions) { action in
                LabeledContent(action.title) {
                    HotKeyRecorder(label: settings.shortcut(for: action).label, actionTitle: action.title) {
                        controller.changeHotKey($0, for: action)
                    }.frame(width: 160, height: 25)
                }
            }
            LabeledContent("划词权限") {
                HStack(spacing: 10) {
                    Text(accessibilityGranted ? "已授权" : "未授权").foregroundStyle(.secondary)
                    Button("系统设置…", action: TranslationController.openAccessibilitySettings)
                }
            }
            .onAppear { accessibilityGranted = AXIsProcessTrusted() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                accessibilityGranted = AXIsProcessTrusted()
            }
        }
    }

    private var engineSummary: String {
        let engines = controller.settings.enabledTranslationEngines
        return engines.isEmpty ? "未启用" : engines.map(\.shortTitle).joined(separator: "、")
    }
}

struct TranslationEngineSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var settings: AppSettings
    @State private var selection: TranslationEngine = .apple

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("翻译引擎").font(.headline)
                Text("拖动排序；第一个引擎由 ⌘↩ 触发，开关控制面板中是否显示")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            List(selection: $selection) {
                ForEach($settings.translationEnginePreferences) { $preference in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $preference.enabled).labelsHidden()
                        Label(preference.engine.title, systemImage: preference.engine.symbol)
                        Spacer()
                        Text(status(for: preference.engine)).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(preference.engine)
                }
                .onMove { settings.moveTranslationEngines(from: $0, to: $1) }
            }
            .frame(height: 168)
            Divider()
            TranslationEngineDetail(engine: selection, settings: settings)
                .id(selection)
        }
        .padding(18)
        .frame(width: 520, height: 620)
    }

    private func status(for engine: TranslationEngine) -> String {
        switch engine {
        case .apple:
            "设备端"
        case .online:
            settings.onlineTranslationService == nil ? "未配置" : "已配置"
        case .youdao:
            settings.youdaoUsesOfficialAPI
                ? (settings.youdaoTranslationConfigured ? "官方 API" : "缺少密钥")
                : "网页"
        case .deepL:
            settings.deepLUsesOfficialAPI
                ? (settings.deepLTranslationConfigured ? "官方 API" : "缺少密钥")
                : "网页"
        }
    }
}

private struct TranslationEngineDetail: View {
    let engine: TranslationEngine
    let settings: AppSettings
    @State private var baseURL: String
    @State private var model: String
    @State private var key = ""
    @State private var deepLOfficial: Bool
    @State private var youdaoOfficial: Bool
    @State private var deepLKey = ""
    @State private var youdaoID = ""
    @State private var youdaoSecret = ""
    @State private var dictionaryID = ""
    @State private var dictionarySecret = ""
    @State private var savedDictionaryID: String?
    @State private var loadedYoudao = false
    @State private var error: String?
    @State private var saved = false

    init(engine: TranslationEngine, settings: AppSettings) {
        self.engine = engine
        self.settings = settings
        _baseURL = State(initialValue: settings.translationBaseURL)
        _model = State(initialValue: settings.translationModel)
        _deepLOfficial = State(initialValue: settings.deepLUsesOfficialAPI)
        _youdaoOfficial = State(initialValue: settings.youdaoUsesOfficialAPI)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Label(engine.title, systemImage: engine.symbol).font(.headline)
                    Text(engine.location).font(.caption).foregroundStyle(.secondary)
                }
                switch engine {
                case .apple:
                    Text("Apple 翻译在设备端运行，不需要 API 配置。")
                        .font(.callout).foregroundStyle(.secondary)
                case .online:
                    onlineForm
                case .deepL:
                    deepLForm
                case .youdao:
                    youdaoForm
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                HStack {
                    if saved {
                        Label("已保存", systemImage: "checkmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("保存", action: save).keyboardShortcut(.defaultAction)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { loadYoudaoIfNeeded() }
        .onChange(of: deepLOfficial) { error = nil; saved = false }
        .onChange(of: youdaoOfficial) {
            error = nil
            saved = false
            if youdaoOfficial { loadYoudaoIfNeeded() }
        }
    }

    private var onlineForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OpenAI 兼容服务").font(.subheadline.weight(.semibold))
            LabeledContent("服务地址") {
                TextField("", text: $baseURL, prompt: Text("https://api.openai.com/v1"))
                    .labelsHidden().textFieldStyle(.roundedBorder)
            }
            LabeledContent("模型") {
                TextField("", text: $model).labelsHidden().textFieldStyle(.roundedBorder)
            }
            LabeledContent("API Key") {
                SecureField("", text: $key, prompt: secretPrompt(settings.onlineTranslationService != nil))
                    .labelsHidden().textFieldStyle(.roundedBorder)
            }
            Text("用于所有 OpenAI 兼容接口，例如 DeepSeek、Ollama 或自建服务。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var deepLForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("使用 DeepL 官方 API", isOn: $deepLOfficial)
            if deepLOfficial {
                LabeledContent("API Key") {
                    SecureField("", text: $deepLKey, prompt: secretPrompt(settings.deepLTranslationConfigured))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
            } else {
                Text("免密钥模式使用 DeepL 网页翻译，速度较慢，且可能受网页改版影响。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var youdaoForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("使用有道官方 API", isOn: $youdaoOfficial)
            if youdaoOfficial {
                LabeledContent("应用 ID") {
                    TextField("", text: $youdaoID).labelsHidden().textFieldStyle(.roundedBorder)
                }
                LabeledContent("应用密钥") {
                    SecureField("", text: $youdaoSecret, prompt: secretPrompt(settings.youdaoTranslationConfigured))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                Divider()
                Text("有道词典（可选）").font(.subheadline.weight(.semibold))
                LabeledContent("词典应用 ID") {
                    TextField("", text: $dictionaryID).labelsHidden().textFieldStyle(.roundedBorder)
                }
                LabeledContent("词典应用密钥") {
                    SecureField("", text: $dictionarySecret, prompt: secretPrompt(savedDictionaryID == dictionaryID))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                Text("需要单独开通词典 API。配置后，单词和短语会优先查词。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("免密钥模式使用有道网页服务，自动查词或翻译。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        saved = false
        do {
            switch engine {
            case .apple:
                break
            case .online:
                guard let service = OnlineTranslationService(baseURL: baseURL, model: model) else {
                    error = "请填写 HTTPS 服务地址和模型。"
                    return
                }
                let enteredKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if enteredKey.isEmpty {
                    guard settings.onlineTranslationService?.endpoint == service.endpoint else {
                        throw OnlineTranslationError.missingKey
                    }
                    _ = try TranslationKeychain.read(for: service.endpoint)
                } else {
                    try TranslationKeychain.save(enteredKey, for: service.endpoint)
                }
                settings.translationBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                settings.translationModel = service.model
            case .deepL:
                if deepLOfficial {
                    let enteredKey = deepLKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if enteredKey.isEmpty {
                        _ = try TranslationKeychain.read(for: DeepLTranslation.credentialAccount)
                    } else {
                        try TranslationKeychain.save(enteredKey, for: DeepLTranslation.credentialAccount)
                    }
                    settings.deepLTranslationConfigured = true
                }
                settings.deepLUsesOfficialAPI = deepLOfficial
            case .youdao:
                if youdaoOfficial, try !saveYoudao() { return }
                settings.youdaoUsesOfficialAPI = youdaoOfficial
            }
            error = nil
            saved = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveYoudao() throws -> Bool {
        let stored = try? YoudaoTranslation.credentials()
        let id = youdaoID.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredSecret = youdaoSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = enteredSecret.isEmpty && stored?.translation.id == id ? stored?.translation.secret ?? "" : enteredSecret
        guard !id.isEmpty, !secret.isEmpty else {
            error = "请填写有道文本翻译的应用 ID 和应用密钥。"
            return false
        }
        let dictID = dictionaryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredDictSecret = dictionarySecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let dictSecret = enteredDictSecret.isEmpty && stored?.dictionary?.id == dictID ? stored?.dictionary?.secret ?? "" : enteredDictSecret
        guard dictID.isEmpty == dictSecret.isEmpty else {
            error = "请同时填写词典应用 ID 和应用密钥。留空可仅使用文本翻译。"
            return false
        }
        try YoudaoTranslation.save(.init(translation: .init(id: id, secret: secret),
                                         dictionary: dictID.isEmpty ? nil : .init(id: dictID, secret: dictSecret)))
        settings.youdaoTranslationConfigured = true
        return true
    }

    private func loadYoudaoIfNeeded() {
        guard engine == .youdao, youdaoOfficial, !loadedYoudao else { return }
        loadedYoudao = true
        guard settings.youdaoTranslationConfigured, let stored = try? YoudaoTranslation.credentials() else { return }
        youdaoID = stored.translation.id
        dictionaryID = stored.dictionary?.id ?? ""
        savedDictionaryID = stored.dictionary?.id
    }

    private func secretPrompt(_ configured: Bool) -> Text {
        Text(configured ? "留空以保留已保存的密钥" : "输入密钥")
    }
}
