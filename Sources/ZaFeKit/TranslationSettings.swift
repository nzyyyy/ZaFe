import ApplicationServices
import SwiftUI
import Translation

enum TranslationLanguages {
    static func supported() async -> [Locale.Language] {
        let supported = await LanguageAvailability().supportedLanguages
        return Set(supported.map(identifier)).map { Locale.Language(identifier: $0) }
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
                TranslationTargetPicker(target: $settings.translationTarget, languages: languages)
            }
            LabeledContent("默认引擎") {
                Picker("默认引擎", selection: $settings.translationEngine) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.title).tag(engine).disabled(engine == .online && settings.onlineTranslationService == nil)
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
    @State private var baseURL: String
    @State private var model: String
    @State private var key = ""
    @State private var error: String?

    init(settings: AppSettings) {
        self.settings = settings
        _baseURL = State(initialValue: settings.translationBaseURL)
        _model = State(initialValue: settings.translationModel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("管理翻译引擎").font(.headline)
            LabeledContent("Apple 翻译", value: "设备端 · 已启用")
            Form {
                Section("OpenAI 兼容服务") {
                    TextField("服务地址", text: $baseURL, prompt: Text("https://api.openai.com/v1"))
                    TextField("模型", text: $model)
                    SecureField("API Key", text: $key, prompt: Text(settings.onlineTranslationService == nil ? "输入 API Key" : "留空以保留当前服务的 API Key"))
                }
            }.formStyle(.grouped)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 420)
    }

    private func save() {
        guard let service = OnlineTranslationService(baseURL: baseURL, model: model) else {
            error = "请填写 HTTPS 服务地址和模型。"
            return
        }
        let enteredKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if enteredKey.isEmpty {
                guard settings.onlineTranslationService?.endpoint == service.endpoint else { throw OnlineTranslationError.missingKey }
                _ = try TranslationKeychain.read(for: service.endpoint)
            } else {
                try TranslationKeychain.save(enteredKey, for: service.endpoint)
            }
            settings.translationBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.translationModel = service.model
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
