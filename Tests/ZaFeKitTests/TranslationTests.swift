import AppKit
import Testing
import WebKit
@testable import ZaFeKit

@MainActor
struct TranslationTests {
    private let target = Locale.Language(identifier: "zh-Hans")
    private var preferences: TranslationLanguagePreferences {
        TranslationLanguagePreferences(primary: target, secondary: Locale.Language(identifier: "en"),
                                       preferred: [target, Locale.Language(identifier: "en")])
    }

    @Test func sourcePlaceholderUsesTheNativeFirstLineOrigin() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 85), styleMask: [],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = TranslationSourceTextView(sourceFrame: CGRect(x: 0, y: 0, width: 360, height: 85))
        window.contentView = editor
        window.makeFirstResponder(editor)
        let placeholder = try #require(editor.placeholderOrigin)
        let caret = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let localCaret = editor.convert(window.convertFromScreen(caret), from: nil)
        #expect(localCaret.height > 0)
        #expect(abs(placeholder.x - localCaret.minX) <= 1)
        #expect(abs(placeholder.y - localCaret.minY) <= 1)
    }

    @Test func sourcePlaceholderHidesDuringIMEAndReturnsAfterClearing() {
        let editor = TranslationSourceTextView(sourceFrame: CGRect(x: 0, y: 0, width: 360, height: 85))
        let useSelection = NSRange(location: NSNotFound, length: 0)
        var changes: [String] = []
        editor.onTextChange = { changes.append($0) }
        #expect(editor.placeholderOrigin != nil)

        editor.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: useSelection)
        #expect(editor.hasMarkedText())
        #expect(editor.placeholderOrigin == nil)
        #expect(changes.isEmpty)

        editor.replaceDocument(with: "")
        #expect(!editor.hasMarkedText())
        #expect(editor.placeholderOrigin != nil)
        #expect(changes.isEmpty)

        editor.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: useSelection)
        editor.insertText("你好", replacementRange: useSelection)
        #expect(!editor.hasMarkedText())
        #expect(editor.placeholderOrigin == nil)
        #expect(changes == ["你好"])
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        editor.deleteBackward(nil)
        #expect(editor.placeholderOrigin != nil)
        #expect(changes == ["你好", ""])
    }

    @Test func entriesWaitForManualSubmissionAndSendTheEditedText() async throws {
        let probe = TranslationProbe()
        let model = TranslationModel { job, _ in await probe.translate(job) }
        let service = try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test-model"))

        for origin in [TranslationOrigin.clipboard, .selection] {
            model.begin(origin, text: "Private draft", target: .language(target), preferences: preferences)
            #expect(model.runs.isEmpty)
            #expect(model.text == "Private draft")
        }
        #expect(await probe.texts.isEmpty)

        model.text = "Approved\ntranslation"
        model.translate(.online, service: .openAI(service))
        model.translate(.online, service: .openAI(service))
        for _ in 0..<100 where model.output(for: .online) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.output(for: .online) == TranslationOutput(text: "译文"))
        #expect(await probe.texts == ["Approved\ntranslation"])
    }

    @Test func editsAndLanguageChangesInvalidateOlderResults() throws {
        let model = TranslationModel()
        model.begin(.input, text: "", target: .language(target), preferences: preferences)
        #expect(!model.canTranslate)
        model.begin(.clipboard, text: "First", target: .language(target), preferences: preferences)
        model.translate(.apple, service: nil)
        let first = try #require(model.run(for: .apple)?.job)
        model.text = "Second"
        #expect(model.run(for: .apple) == nil)
        model.translate(.apple, service: nil)
        let second = try #require(model.run(for: .apple)?.job)
        model.complete(first, output: TranslationOutput(text: "过期"))
        #expect(model.output(for: .apple) == nil)
        #expect(model.run(for: .apple)?.job == second)
        model.complete(second, output: TranslationOutput(text: "第二段"))
        #expect(model.output(for: .apple) == TranslationOutput(text: "第二段"))
        model.target = .language(Locale.Language(identifier: "ja"))
        #expect(model.output(for: .apple) == nil)
        model.translate(.apple, service: nil)
        let third = try #require(model.run(for: .apple)?.job)
        model.source = Locale.Language(identifier: "en")
        model.complete(third, output: TranslationOutput(text: "過去の結果"))
        #expect(model.output(for: .apple) == nil)
        model.reset()
        #expect(model.text.isEmpty)
        #expect(model.runs.isEmpty)
    }

    @Test func enginesTranslateIndependentlyAndKeepTheirOwnResults() async throws {
        let model = TranslationModel { job, _ in
            if job.engine == .youdao { throw OnlineTranslationError.server }
            return TranslationOutput(text: "译文-\(job.engine.rawValue)")
        }
        model.begin(.input, text: "Parallel text", target: .language(target), preferences: preferences)
        model.translate(.online, service: .openAI(try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test"))))
        model.translate(.youdao, service: .youdao(useOfficialAPI: false))
        model.translate(.deepL, service: .deepL(useOfficialAPI: false))
        for _ in 0..<100 where model.runs.filter({ $0.isRunning }).count > 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.output(for: .online) == TranslationOutput(text: "译文-online"))
        #expect(model.output(for: .deepL) == TranslationOutput(text: "译文-deepL"))
        #expect(model.run(for: .youdao)?.failure != nil)
        #expect(model.runs.count == 3)
    }

    @Test func automaticTargetFollowsTheSourceLanguage() {
        let zh = Locale.Language(identifier: "zh-Hans")
        let en = Locale.Language(identifier: "en")
        let ja = Locale.Language(identifier: "ja")
        let chineseFirst = TranslationLanguagePreferences(primary: zh, secondary: en, preferred: [zh, en])
        #expect(TranslationLanguages.autoTarget(source: nil, preferences: chineseFirst) == zh)
        #expect(TranslationLanguages.autoTarget(source: zh, preferences: chineseFirst) == en)
        #expect(TranslationLanguages.autoTarget(source: en, preferences: chineseFirst) == zh)
        #expect(TranslationLanguages.autoTarget(source: ja, preferences: chineseFirst) == zh)

        let englishFirst = TranslationLanguagePreferences(primary: en, secondary: zh, preferred: [en, zh])
        #expect(TranslationLanguages.autoTarget(source: en, preferences: englishFirst) == zh)
        #expect(TranslationLanguages.autoTarget(source: zh, preferences: englishFirst) == en)
        #expect(TranslationLanguages.autoTarget(source: ja, preferences: englishFirst) == en)

        let regionalEnglish = TranslationLanguagePreferences(primary: Locale.Language(identifier: "en-CN"),
                                                            secondary: zh, preferred: [en, zh])
        #expect(TranslationLanguages.autoTarget(source: en, preferences: regionalEnglish) == zh)
    }

    @Test func detectsCommonInputLanguages() {
        let preferred = preferences.preferred
        #expect(TranslationLanguageDetector.detect("Hello world, this is a test.", preferred: preferred)?.languageCode?.identifier == "en")
        #expect(TranslationLanguageDetector.detect("这是一段简体中文。", preferred: preferred)?.languageCode?.identifier == "zh")
        #expect(TranslationLanguageDetector.detect("こんにちは、世界。", preferred: preferred)?.languageCode?.identifier == "ja")
        #expect(TranslationLanguageDetector.detect("안녕하세요 세계", preferred: preferred)?.languageCode?.identifier == "ko")
        #expect(TranslationLanguageDetector.detect("apple", preferred: preferred)?.languageCode?.identifier == "en")
        #expect(TranslationLanguageDetector.detect("好", preferred: preferred)?.languageCode?.identifier == "zh")
        #expect(TranslationLanguageDetector.detect("   ", preferred: preferred) == nil)
    }

    @Test func onlineRequestsValidateEndpointAndDecodeOnlyTranslation() throws {
        #expect(OnlineTranslationService(baseURL: "http://example.test/v1", model: "model") == nil)
        #expect(OnlineTranslationService(baseURL: "https://name:secret@example.test", model: "model") == nil)
        #expect(OnlineTranslationService(baseURL: "https://example.test?key=secret", model: "model") == nil)
        #expect(OnlineTranslationService(baseURL: "https://example.test", model: " ") == nil)
        let service = try #require(OnlineTranslationService(baseURL: "https://example.test/v1/", model: " model "))
        let job = TranslationJob(text: "first line\nsecond line", source: nil, target: target, engine: .online)
        let request = try service.request(for: job, key: "fake-key")
        #expect(request.url?.absoluteString == "https://example.test/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-key")
        let requestBody = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(body["model"] as? String == "model")
        #expect(messages.last == ["role": "user", "content": job.text])

        let reply = Data(#"{"choices":[{"message":{"content":"译文","reasoning_content":"内部推理"}}]}"#.utf8)
        #expect(try OnlineTranslationService.result(from: reply, status: 200) == "译文")
        #expect(throws: OnlineTranslationError.authentication) { try OnlineTranslationService.result(from: reply, status: 401) }
        #expect(throws: OnlineTranslationError.rateLimited) { try OnlineTranslationService.result(from: reply, status: 429) }
        #expect(throws: OnlineTranslationError.emptyResult) { try OnlineTranslationService.result(from: Data(), status: 200) }
    }

    @Test func ChineseLanguageChoicesPreserveTheWritingSystem() {
        #expect(TranslationLanguages.identifier(target) == "zh-Hans")
        #expect(TranslationLanguages.identifier(.init(identifier: "zh-TW")) == "zh-Hant")
    }

    @Test func deepLUsesTheKeyTierAndRoleSpecificLanguageVariants() throws {
        let auto = TranslationJob(text: "Translate this", source: nil, target: .init(identifier: "zh-Hant"), engine: .deepL)
        let free = try DeepLTranslation.request(for: auto, key: "mock:fx")
        #expect(free.url?.host == "api-free.deepl.com")
        #expect(free.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key mock:fx")
        let autoData = try #require(free.httpBody)
        let autoBody = try #require(try JSONSerialization.jsonObject(with: autoData) as? [String: Any])
        #expect(autoBody["text"] as? [String] == [auto.text])
        #expect(autoBody["source_lang"] == nil)
        #expect(autoBody["target_lang"] as? String == "ZH-HANT")

        let explicit = TranslationJob(text: "您好", source: .init(identifier: "zh-Hant"),
                                      target: .init(identifier: "en-GB"), engine: .deepL)
        let pro = try DeepLTranslation.request(for: explicit, key: "mock")
        #expect(pro.url?.host == "api.deepl.com")
        let proData = try #require(pro.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: proData) as? [String: Any])
        #expect(body["source_lang"] as? String == "ZH")
        #expect(body["target_lang"] as? String == "EN-GB")
        #expect(try DeepLTranslation.result(from: Data(#"{"translations":[{"text":"Hello"}]}"#.utf8), status: 200) == "Hello")
        #expect(throws: OnlineTranslationError.quota) { try DeepLTranslation.result(from: Data(), status: 456) }
    }

    @Test func deepLWithoutCredentialsUsesThePublicPageWithEncodedText() throws {
        let job = TranslationJob(text: #"a/b?c#d|e\f"#, source: .init(identifier: "en"), target: .init(identifier: "en-GB"), engine: .deepL)
        let page = try DeepLTranslation.webPage(for: job)
        #expect(page.url.host == "www.deepl.com")
        #expect(page.url.path == "/en/translator")
        #expect(page.url.absoluteString.hasSuffix("#en/en-gb/a%5C%2Fb%3Fc%23d%5C%7Ce%5C%5Cf"))
        let auto = TranslationJob(text: "apple", source: nil, target: target, engine: .deepL)
        let autoPage = try DeepLTranslation.webPage(for: auto)
        #expect(autoPage.url.fragment == nil)
        #expect(autoPage.input?.text == "apple")
        #expect(autoPage.input?.source == "autodetect")
        #expect(autoPage.input?.target == "zh-hans")
    }

    @Test func youdaoWithoutCredentialsReturnsDictionaryOrTranslatedText() async throws {
        let word = TranslationJob(text: "run into", source: .init(identifier: "en"), target: target, engine: .youdao)
        let entry = Data("""
            <html><body><div id="phrsListTab">
            <h2><span class="keyword">run into</span>
            <span class="pronounce">英 <span class="phonetic">[rʌn]</span></span>
            <span class="pronounce">美 <span class="phonetic">[rʌn US]</span></span></h2>
            <div class="trans-container"><ul><li>偶然遇见 &amp; 碰到；撞上</li></ul>
            <p class="additional">[ 过去式 ran into 过去分词 run into ]</p></div>
            </div><div id="webPhrase"><p class="wordGroup">
            <span class="contentTitle"><a>run into trouble</a></span>遇到麻烦
            </p></div><div id="collinsResult"><span class="via rank">CET4 TEM4</span></div>
            </body></html>
            """.utf8)
        let found = YoudaoWebProbe(dictionaryReply: entry)
        let lookupResult = try await YoudaoWebTranslation.translate(word, send: found.send, translatePage: found.translatePage)
        let dictionary = try #require(lookupResult.dictionary)
        #expect(dictionary.word == "run into")
        #expect(dictionary.summary == "偶然遇见 & 碰到")
        #expect(dictionary.pronunciation.map(\.language) == ["en-GB", "en-US"])
        #expect(dictionary.forms == [.init(label: "过去式", text: "ran into"), .init(label: "过去分词", text: "run into")])
        #expect(dictionary.phrases == [.init(label: "run into trouble", text: "遇到麻烦")])
        #expect(dictionary.tags == ["CET4", "TEM4"])
        #expect(lookupResult.text.contains("偶然遇见 & 碰到；撞上"))
        let lookupURL = "https://dict.youdao.com/w/eng/run%20into/"
        #expect(await found.addresses == [lookupURL])
        #expect(await found.pageInputs.isEmpty)

        let missing = YoudaoWebProbe(dictionaryReply: Data("<html><body>无词条</body></html>".utf8))
        let fallBack = try await YoudaoWebTranslation.translate(word, send: missing.send, translatePage: missing.translatePage)
        #expect(fallBack == TranslationOutput(text: "网页译文"))
        #expect(await missing.addresses == [lookupURL])
        #expect(await missing.pageInputs.map(\.text) == ["run into"])

        let sentence = TranslationJob(text: "This is a test? a+b&c=d", source: .init(identifier: "en"),
                                      target: .init(identifier: "ja"), engine: .youdao)
        let direct = YoudaoWebProbe(dictionaryReply: Data())
        let result = try await YoudaoWebTranslation.translate(sentence, send: direct.send, translatePage: direct.translatePage)
        #expect(result == TranslationOutput(text: "网页译文"))
        #expect(await direct.addresses.isEmpty)
        let input = try #require(await direct.pageInputs.first)
        #expect(input.text == sentence.text)
        #expect(input.source == "en")
        #expect(input.target == "ja")
    }

    @Test func webTranslationReadsOnlyTheProviderResultField() async throws {
        let view = WKWebView()
        let url = try #require(URL(string: "https://www.deepl.com/en/translator"))
        view.loadHTMLString("""
            <div data-testid="translator-source-input"><div data-content>Source</div></div>
            <div data-testid="translator-target-input"><div data-content>译文</div></div>
            <div>广告和错误提示</div>
            """, baseURL: url)
        let page = TranslationWebPage(url: url)
        for _ in 0..<100 {
            if let text = try? await TranslationWebReader.translatedText(in: view, page: page) {
                #expect(text == "译文")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("The WebKit fixture did not expose the translation field")
    }

    @Test func youdaoSignsLongInputAndFormEncodesLiteralPlus() throws {
        let application = YoudaoTranslation.Application(id: "test", secret: "secret")
        #expect(YoudaoTranslation.signature(text: "12345678901234567890123", application: application,
                                            salt: "salt", timestamp: "1700000000") ==
                "089c5351405f3363143d73f6c0e5566d1e6e5e328aa6dec155a68edddd264d41")
        let job = TranslationJob(text: "a+b & 中文", source: nil, target: target, engine: .youdao)
        let request = try YoudaoTranslation.translationRequest(for: job, application: application)
        let form = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(form.contains("q=a%2Bb%20%26%20"))
        #expect(form.contains("signType=v3"))
        #expect(form.contains("from=auto"))
        #expect(form.contains("to=zh-CHS"))
        #expect(!form.contains(application.secret))
    }

    @Test func youdaoReturnsDictionaryEntriesAndFallsBackToTranslation() async throws {
        let translation = YoudaoTranslation.Application(id: "translator", secret: "mock")
        let dictionary = YoudaoTranslation.Application(id: "dictionary", secret: "mock")
        let credentials = YoudaoTranslation.Credentials(translation: translation, dictionary: dictionary)
        let word = TranslationJob(text: "apple", source: nil, target: target, engine: .youdao)
        let probe = YoudaoProbe(dictionaryReply: #"{"errorCode":"0","result":[{"ec":{"isWord":true,"basic":{"usPhonetic":"æpəl","ukPhonetic":"æp(ə)l","explains":[{"pos":"n.","trans":"苹果"}],"examType":["CET4"],"wordFormats":[{"name":"复数","value":"apples"}]},"phrases":[{"phrase":"apple pie","meanings":["苹果派"]}]}}]}"#)
        let item = try await YoudaoTranslation.translate(word, credentials: credentials, send: probe.send)
        let entry = try #require(item.dictionary)
        #expect(entry.word == "apple")
        #expect(entry.definitions == ["n. 苹果"])
        #expect(entry.pronunciation.map(\.language) == ["en-US", "en-GB"])
        #expect(entry.forms == [.init(label: "复数", text: "apples")])
        #expect(entry.tags == ["CET4"])
        #expect(entry.phrases == [.init(label: "apple pie", text: "苹果派")])
        #expect(await probe.paths == ["/v2/dict"])

        let phrase = TranslationJob(text: "run into", source: nil, target: target, engine: .youdao)
        let found = YoudaoProbe(dictionaryReply: #"{"errorCode":"0","result":[{"ec":{"isWord":true,"basic":{"explains":[{"pos":"","text":null,"trans":"遇到"}]}}}]}"#)
        let phraseResult = try await YoudaoTranslation.translate(phrase, credentials: credentials, send: found.send)
        #expect(phraseResult.dictionary?.definitions == ["遇到"])
        let missed = YoudaoProbe(dictionaryReply: #"{"errorCode":"120"}"#)
        #expect(try await YoudaoTranslation.translate(phrase, credentials: credentials, send: missed.send) == TranslationOutput(text: "译文"))
        #expect(await missed.paths == ["/v2/dict", "/api"])

        let sentence = TranslationJob(text: "I ran into a problem.", source: nil, target: target, engine: .youdao)
        let direct = YoudaoProbe(dictionaryReply: "")
        #expect(try await YoudaoTranslation.translate(sentence, credentials: credentials, send: direct.send) == TranslationOutput(text: "译文"))
        #expect(await direct.paths == ["/api"])
        let chinese = Data(#"{"errorCode":"0","result":[{"yw":{"isWord":true,"wordNet":[{"phonetic":"hǎo","meanings":[{"meaning":"优点多"}]}]}}]}"#.utf8)
        let chineseEntry = try YoudaoTranslation.dictionaryResult(from: chinese, status: 200, dictionary: "yw", word: "好", source: "zh-CHS")
        #expect(chineseEntry?.definitions == ["优点多"])
        #expect(chineseEntry?.pronunciation.first?.phonetic == "hǎo")
    }

    @Test func placementPrefersClearAreaBesideTheSelectionAndClampsSecondaryDisplay() {
        let display = CGRect(x: -1200, y: 120, width: 1200, height: 760)
        let selection = CGRect(x: -230, y: 140, width: 195, height: 28)
        let frame = TranslationController.frame(in: display, anchor: selection, pointer: .zero, compact: false)
        #expect(display.insetBy(dx: 8, dy: 8).contains(frame))
        #expect(frame.minY >= selection.maxY)
        #expect(!frame.intersects(selection))
    }

    @Test func dynamicPanelHeightKeepsTheTopEdgeAndClampsToTheScreen() {
        let screen = CGRect(x: -800, y: 40, width: 800, height: 700)
        let current = CGRect(x: -580, y: 252, width: 460, height: 480)
        let expanded = TranslationController.frame(for: current, visible: screen, height: 620)
        #expect(expanded.height == 620)
        #expect(expanded.maxY == current.maxY)
        #expect(expanded.minX == current.minX)
        #expect(TranslationController.frame(for: expanded, visible: screen, height: 480) == current)
        let nearBottom = current.offsetBy(dx: 0, dy: -190)
        let clamped = TranslationController.frame(for: nearBottom, visible: screen, height: 760)
        #expect(screen.insetBy(dx: 8, dy: 8).contains(clamped))
    }
}

private actor TranslationProbe {
    private(set) var texts: [String] = []

    func translate(_ job: TranslationJob) -> TranslationOutput {
        texts.append(job.text)
        return TranslationOutput(text: "译文")
    }
}

private actor YoudaoProbe {
    let dictionaryReply: String
    private(set) var paths: [String] = []

    init(dictionaryReply: String) { self.dictionaryReply = dictionaryReply }

    func send(_ request: URLRequest) async -> (Data, Int?) {
        let path = request.url?.path ?? ""
        paths.append(path)
        let body = path == "/v2/dict" ? dictionaryReply : #"{"errorCode":"0","translation":["译文"]}"#
        return (Data(body.utf8), 200)
    }
}

private actor YoudaoWebProbe {
    let dictionaryReply: Data
    private(set) var addresses: [String] = []
    private(set) var pageInputs: [TranslationWebPage.Input] = []

    init(dictionaryReply: Data) { self.dictionaryReply = dictionaryReply }

    func send(_ request: URLRequest) async -> (Data, Int?) {
        addresses.append(request.url?.absoluteString ?? "")
        return (dictionaryReply, 200)
    }

    func translatePage(_ page: TranslationWebPage) async throws -> String {
        guard let input = page.input else { throw OnlineTranslationError.webUnavailable }
        pageInputs.append(input)
        return "网页译文"
    }
}
