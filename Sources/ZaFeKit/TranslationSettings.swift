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

    var body: some View {
        Picker("目标语言", selection: $target) {
            ForEach(TranslationLanguages.options(languages, including: .init(identifier: target)), id: \.self) { language in
                Text(TranslationLanguages.label(language)).tag(TranslationLanguages.identifier(language))
            }
        }.labelsHidden().accessibilityLabel("目标语言")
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
                                        languages: TranslationLanguages.choices(for: settings.translationEngine, system: languages))
            }
            LabeledContent("默认引擎") {
                Picker("默认引擎", selection: $settings.translationEngine) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.title).tag(engine).disabled(!settings.isTranslationEngineAvailable(engine))
                    }
                }.labelsHidden().accessibilityLabel("默认引擎")
            }
            Button("管理翻译引擎…") { showEngineSettings = true }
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
}

struct TranslationEngineSettings: View {
    @Environment(\.dismiss) private var dismiss
    let settings: AppSettings
    @State private var engine: TranslationEngine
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

    init(settings: AppSettings) {
        self.settings = settings
        _engine = State(initialValue: settings.translationEngine.isOnline ? settings.translationEngine : .online)
        _baseURL = State(initialValue: settings.translationBaseURL)
        _model = State(initialValue: settings.translationModel)
        _deepLOfficial = State(initialValue: settings.deepLUsesOfficialAPI)
        _youdaoOfficial = State(initialValue: settings.youdaoUsesOfficialAPI)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("管理翻译引擎").font(.headline)
            LabeledContent("Apple 翻译", value: "设备端 · 已启用")
            Picker("在线引擎", selection: $engine) {
                ForEach(TranslationEngine.allCases.filter(\.isOnline)) { engine in
                    Text(engine.title).tag(engine)
                }
            }
            Form {
                switch engine {
                case .apple: EmptyView()
                case .online:
                    Section("OpenAI 兼容服务") {
                        TextField("服务地址", text: $baseURL, prompt: Text("https://api.openai.com/v1"))
                        TextField("模型", text: $model)
                        SecureField("API Key", text: $key, prompt: secretPrompt(settings.onlineTranslationService != nil))
                    }
                case .deepL:
                    Section("DeepL") {
                        Toggle("使用 DeepL 官方 API", isOn: $deepLOfficial)
                        if deepLOfficial {
                            SecureField("API Key", text: $deepLKey, prompt: secretPrompt(settings.deepLTranslationConfigured))
                        } else {
                            Text("免密钥模式使用 DeepL 网页翻译服务。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .youdao:
                    Section("有道") {
                        Toggle("使用有道官方 API", isOn: $youdaoOfficial)
                        if youdaoOfficial {
                            TextField("应用 ID", text: $youdaoID)
                            SecureField("应用密钥", text: $youdaoSecret, prompt: secretPrompt(settings.youdaoTranslationConfigured))
                        } else {
                            Text("免密钥模式使用有道网页服务，自动查词或翻译。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if youdaoOfficial {
                        Section("有道词典（可选）") {
                            TextField("词典应用 ID", text: $dictionaryID)
                            SecureField("词典应用密钥", text: $dictionarySecret, prompt: secretPrompt(savedDictionaryID == dictionaryID))
                            Text("需要单独开通词典 API。配置后，单词和短语会优先查词。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.formStyle(.grouped)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 440)
        .onChange(of: engine) { error = nil }
        .onChange(of: deepLOfficial) { error = nil }
        .onChange(of: youdaoOfficial) { error = nil }
        .task(id: engine == .youdao && youdaoOfficial) {
            guard engine == .youdao, youdaoOfficial, !loadedYoudao else { return }
            loadedYoudao = true
            guard settings.youdaoTranslationConfigured, let stored = try? YoudaoTranslation.credentials() else { return }
            youdaoID = stored.translation.id
            dictionaryID = stored.dictionary?.id ?? ""
            savedDictionaryID = stored.dictionary?.id
        }
    }

    private func save() {
        do {
            switch engine {
            case .apple: return
            case .online:
                guard let service = OnlineTranslationService(baseURL: baseURL, model: model) else {
                    error = "请填写 HTTPS 服务地址和模型。"
                    return
                }
                let enteredKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if enteredKey.isEmpty {
                    guard settings.onlineTranslationService?.endpoint == service.endpoint else { throw OnlineTranslationError.missingKey }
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
            dismiss()
        } catch { self.error = error.localizedDescription }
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

    private func secretPrompt(_ configured: Bool) -> Text {
        Text(configured ? "留空以保留已保存的密钥" : "输入密钥")
    }
}
