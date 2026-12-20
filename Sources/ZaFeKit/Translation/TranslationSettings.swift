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

struct TranslationModelEditor: View {
    let configuration: ModelTranslationConfiguration
    let isNew: Bool
    let save: (ModelTranslationConfiguration, String) throws -> Void
    let delete: () throws -> Void
    let cancelNew: () -> Void
    let changed: (Bool) -> Void
    @State private var draft: ModelTranslationConfiguration
    @State private var key = ""
    @State private var error: String?
    @State private var saved = false
    @State private var confirmsDeletion = false

    init(configuration: ModelTranslationConfiguration, isNew: Bool,
         save: @escaping (ModelTranslationConfiguration, String) throws -> Void,
         delete: @escaping () throws -> Void, cancelNew: @escaping () -> Void, changed: @escaping (Bool) -> Void) {
        self.changed = changed
        self.configuration = configuration
        self.isNew = isNew
        self.save = save
        self.delete = delete
        self.cancelNew = cancelNew
        _draft = State(initialValue: configuration)
    }

    private var endpoint: URL? {
        OnlineTranslationService.endpoint(for: draft.address, apiProtocol: draft.apiProtocol)
    }

    private var canKeepKey: Bool {
        !isNew && draft.apiProtocol == configuration.apiProtocol && endpoint == configuration.service?.endpoint && endpoint != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Label { Text(TranslationEngine.online.title) } icon: { FoldIcon(TranslationEngine.online.symbol) }.font(.headline)
                LabeledContent("显示名称") {
                    TextField("显示名称", text: $draft.name, prompt: Text("默认使用模型 ID")).literalInput(.zafeSetting).labelsHidden()
                }
                Picker("协议", selection: $draft.apiProtocol) {
                    ForEach(ModelTranslationProtocol.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("服务地址") {
                    TextField("服务地址", text: $draft.address, prompt: Text(draft.apiProtocol.exampleAddress)).literalInput(.zafeSetting).labelsHidden()
                }
                if let endpoint {
                    Text(endpoint.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityLabel("请求地址 \(endpoint.absoluteString)")
                } else if !draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("请输入与所选协议匹配的 HTTPS 地址。").font(.caption).foregroundStyle(.red)
                }
                LabeledContent("模型 ID") {
                    TextField("模型 ID", text: $draft.model).literalInput(.zafeSetting).labelsHidden()
                }
                LabeledContent("API Key") {
                    SecureField("API Key", text: $key, prompt: Text(canKeepKey ? "留空则保留原密钥" : "输入密钥")).literalInput(.zafeSetting)
                        .labelsHidden()
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                HStack {
                    if !isNew {
                        Button("删除…", role: .destructive) { confirmsDeletion = true }
                    }
                    Spacer()
                    if saved { Label { Text("已保存") } icon: { FoldIcon("checkmark.circle") }.foregroundStyle(.secondary) }
                    Button("取消") {
                        if isNew { cancelNew() }
                        else { draft = configuration; key = ""; error = nil; saved = false }
                    }
                    Button("保存") {
                        perform {
                            try save(draft, key)
                            key = ""
                            saved = true
                        }
                    }
                    .disabled(endpoint == nil || draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: draft) { error = nil; saved = false; changed(draft != configuration || !key.isEmpty) }
        .onChange(of: key) { changed(draft != configuration || !key.isEmpty); if !key.isEmpty { error = nil; saved = false } }
        .alert("删除「\(configuration.title)」？", isPresented: $confirmsDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { perform(delete) }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
            saved = false
        }
    }
}

struct TranslationEngineDetail: View {
    let engine: TranslationEngine
    let settings: AppSettings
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

    private let changed: (Bool) -> Void

    private func tracked<T>(_ binding: Binding<T>) -> Binding<T> {
        Binding(get: { binding.wrappedValue }, set: {
            binding.wrappedValue = $0
            saved = false
            changed(true)
        })
    }

    init(engine: TranslationEngine, settings: AppSettings, changed: @escaping (Bool) -> Void) {
        self.changed = changed
        self.engine = engine
        self.settings = settings
        _deepLOfficial = State(initialValue: settings.deepLUsesOfficialAPI)
        _youdaoOfficial = State(initialValue: settings.youdaoUsesOfficialAPI)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Label { Text(engine.title) } icon: { FoldIcon(engine.symbol) }.font(.headline)
                    Text(engine.location).font(.caption).foregroundStyle(.secondary)
                }
                switch engine {
                case .apple:
                    Text("Apple 翻译在设备端运行，不需要 API 配置。")
                        .font(.callout).foregroundStyle(.secondary)
                case .online:
                    EmptyView()
                case .deepL:
                    deepLForm
                case .youdao:
                    youdaoForm
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                HStack {
                    if saved {
                        Label { Text("已保存") } icon: { FoldIcon("checkmark.circle") }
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

    private var deepLForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("使用 DeepL 官方 API", isOn: tracked($deepLOfficial))
            if deepLOfficial {
                LabeledContent("API Key") {
                    SecureField("", text: tracked($deepLKey), prompt: secretPrompt(settings.deepLTranslationConfigured)).literalInput(.zafeSetting)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
            } else {
                Text("免密钥模式使用 DeepL 匿名接口，无需 API Key。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var youdaoForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("使用有道官方 API", isOn: tracked($youdaoOfficial))
            if youdaoOfficial {
                LabeledContent("应用 ID") {
                    TextField("", text: tracked($youdaoID)).literalInput(.zafeSetting).labelsHidden().textFieldStyle(.roundedBorder)
                }
                LabeledContent("应用密钥") {
                    SecureField("", text: tracked($youdaoSecret), prompt: secretPrompt(settings.youdaoTranslationConfigured)).literalInput(.zafeSetting)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                Divider()
                Text("有道词典（可选）").font(.subheadline.weight(.semibold))
                LabeledContent("词典应用 ID") {
                    TextField("", text: tracked($dictionaryID)).literalInput(.zafeSetting).labelsHidden().textFieldStyle(.roundedBorder)
                }
                LabeledContent("词典应用密钥") {
                    SecureField("", text: tracked($dictionarySecret), prompt: secretPrompt(savedDictionaryID == dictionaryID)).literalInput(.zafeSetting)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                Text("需要单独开通词典 API。配置后，单词和短语会优先查词。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("免密钥模式使用有道匿名接口，自动查词或翻译。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        saved = false
        do {
            switch engine {
            case .apple, .online:
                break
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
            changed(false)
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
        Text(configured ? "留空则保留原密钥" : "输入密钥")
    }
}
