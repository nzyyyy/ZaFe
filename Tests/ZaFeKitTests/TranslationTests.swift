import CoreGraphics
import Foundation
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct TranslationTests {
    private let target = Locale.Language(identifier: "zh-Hans")
    private var preferences: TranslationLanguagePreferences {
        TranslationLanguagePreferences(primary: target, secondary: Locale.Language(identifier: "en"),
                                       preferred: [target, Locale.Language(identifier: "en")])
    }

    @Test func entriesWaitForManualSubmissionAndSendTheEditedText() async throws {
        let probe = TranslationProbe()
        let model = TranslationModel { job, _ in await probe.translate(job) }
        let service = try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test-model"))

        for origin in [TranslationOrigin.clipboard, .selection] {
            model.begin(origin, text: "Private draft", target: .language(target), preferences: preferences)
            #expect(model.runs.isEmpty)
            #expect(model.text == "Private draft")
            #expect(model.origin == (origin == .selection ? .input : .clipboard))
        }
        #expect(await probe.texts.isEmpty)

        let modelID = TranslationEngineID.model(UUID())
        model.text = "Approved\ntranslation"
        model.translate(modelID, service: .model(service))
        model.translate(modelID, service: .model(service))
        for _ in 0..<100 where model.output(for: modelID) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.output(for: modelID) == TranslationOutput(text: "译文"))
        #expect(await probe.texts == ["Approved\ntranslation"])
    }

    @Test func editsKeepLastSuccessUntilRefreshCompletes() throws {
        let model = TranslationModel()
        let id = TranslationEngineID.builtIn(.apple)
        model.text = "first"
        model.translate(id, service: nil)
        let first = try #require(model.run(for: id)?.job)
        model.complete(first, output: TranslationOutput(text: "第一段"))
        model.text = "second"
        model.translate(id, service: nil)
        let second = try #require(model.run(for: id)?.job)
        #expect(model.isRunning(id))
        var copied = ""
        model.copy(id) { copied = $0 }
        #expect(copied == "第一段")
        model.text = ""
        model.complete(second, output: TranslationOutput(text: "过期"))
        #expect(model.output(for: id)?.text == "第一段")
        #expect(model.run(for: id)?.job == first)
        model.text = "third"
        model.translate(id, service: nil)
        let third = try #require(model.run(for: id)?.job)
        model.complete(third, output: TranslationOutput(text: "第三段"))
        #expect(model.output(for: id)?.text == "第三段")
        #expect(!model.copiedEngines.contains(id))
    }

    @Test func editsCancelPendingJobsAndLanguageChangesClearResults() throws {
        let model = TranslationModel()
        model.begin(.input, text: "", target: .language(target), preferences: preferences)
        #expect(!model.canTranslate)
        model.begin(.clipboard, text: "First", target: .language(target), preferences: preferences)
        model.translate(.builtIn(.apple), service: nil)
        let first = try #require(model.run(for: .builtIn(.apple))?.job)
        model.text = "Second"
        #expect(model.run(for: .builtIn(.apple)) == nil)
        model.translate(.builtIn(.apple), service: nil)
        let second = try #require(model.run(for: .builtIn(.apple))?.job)
        model.complete(first, output: TranslationOutput(text: "过期"))
        #expect(model.output(for: .builtIn(.apple)) == nil)
        #expect(model.run(for: .builtIn(.apple))?.job == second)
        model.complete(second, output: TranslationOutput(text: "第二段"))
        #expect(model.output(for: .builtIn(.apple)) == TranslationOutput(text: "第二段"))
        model.target = .language(Locale.Language(identifier: "ja"))
        #expect(model.output(for: .builtIn(.apple)) == nil)
        model.translate(.builtIn(.apple), service: nil)
        let third = try #require(model.run(for: .builtIn(.apple))?.job)
        model.source = Locale.Language(identifier: "en")
        model.complete(third, output: TranslationOutput(text: "過去の結果"))
        #expect(model.output(for: .builtIn(.apple)) == nil)
        model.reset()
        #expect(model.text.isEmpty)
        #expect(model.runs.isEmpty)
    }

    @Test func reopeningThePanelKeepsThePreviousTextAndResults() throws {
        let model = TranslationModel()
        model.begin(.clipboard, text: "Kept text", target: .language(target), preferences: preferences)
        model.translate(.builtIn(.apple), service: nil)
        let job = try #require(model.run(for: .builtIn(.apple))?.job)
        model.complete(job, output: TranslationOutput(text: "保留的译文"))

        model.resume(preferences: preferences)

        #expect(model.origin == .input)
        #expect(model.text == "Kept text")
        #expect(model.output(for: .builtIn(.apple)) == TranslationOutput(text: "保留的译文"))
        #expect(model.focusOnOpen)
    }

    @Test func enginesTranslateIndependentlyAndKeepTheirOwnResults() async throws {
        let model = TranslationModel { job, _ in
            if job.engineID.engine == .youdao { throw OnlineTranslationError.server }
            return TranslationOutput(text: "译文-\(job.engineID.engine.rawValue)")
        }
        model.begin(.input, text: "Parallel text", target: .language(target), preferences: preferences)
        let modelID = TranslationEngineID.model(UUID())
        model.translate(modelID, service: .model(try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test"))))
        model.translate(.builtIn(.youdao), service: .youdao(useOfficialAPI: false))
        model.translate(.builtIn(.deepL), service: .deepL(useOfficialAPI: false))
        for _ in 0..<100 where model.runs.filter({ $0.isRunning }).count > 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.output(for: modelID) == TranslationOutput(text: "译文-online"))
        #expect(model.output(for: .builtIn(.deepL)) == TranslationOutput(text: "译文-deepL"))
        #expect(model.run(for: .builtIn(.youdao))?.failure != nil)
        #expect(model.runs.count == 3)
    }

    @Test func connectionFailureCanRetrySameInput() async throws {
        actor Service {
            var attempts = 0
            func request() throws -> TranslationOutput {
                attempts += 1
                if attempts == 1 { throw OnlineTranslationError.server }
                return TranslationOutput(text: "已恢复")
            }
        }
        let service = Service()
        let model = TranslationModel { _, _ in try await service.request() }
        let id = TranslationEngineID.builtIn(.deepL)
        model.begin(.input, text: "Retry", target: .language(target), preferences: preferences)
        for attempt in 1...2 {
            model.translate(id, service: .deepL(useOfficialAPI: false))
            for _ in 0..<100 where model.run(for: id)?.isRunning == true {
                try await Task.sleep(for: .milliseconds(5))
            }
            if attempt == 1 { #expect(model.run(for: id)?.failure != nil) }
        }
        #expect(model.run(for: id)?.failure == nil)
        #expect(model.output(for: id) == TranslationOutput(text: "已恢复"))
        #expect(model.text == "Retry")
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
        let job = TranslationJob(text: "first line\nsecond line", source: nil, target: target, engineID: .model(UUID()))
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

    @Test func compatibleEndpointsKeepTheirBasePathAndMatchTheSelectedProtocol() {
        let base = "https://example.test/gateway/v1"
        for apiProtocol in ModelTranslationProtocol.allCases {
            let full = base + apiProtocol.path
            #expect(OnlineTranslationService.endpoint(for: base + "/", apiProtocol: apiProtocol)?.absoluteString == full)
            #expect(OnlineTranslationService.endpoint(for: full + "/", apiProtocol: apiProtocol)?.absoluteString == full)
            for other in ModelTranslationProtocol.allCases where other != apiProtocol {
                #expect(OnlineTranslationService.endpoint(for: full, apiProtocol: other) == nil)
            }
        }
    }

    @Test func responsesAndMessagesUseTheirOwnRequestAndTextFormats() throws {
        let job = TranslationJob(text: "first line\nsecond line", source: .init(identifier: "en"), target: target, engineID: .model(UUID()))
        for apiProtocol in [ModelTranslationProtocol.responses, .messages] {
            let service = try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test-model", apiProtocol: apiProtocol))
            let request = try service.request(for: job, key: "fixture-key")
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1" + apiProtocol.path)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let bodyData = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(body["model"] as? String == "test-model")
            #expect(body["stream"] as? Bool == false)
            if apiProtocol == .responses {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
                #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
                #expect(body["store"] as? Bool == false)
                #expect(body["input"] as? String == job.text)
                #expect((body["instructions"] as? String)?.contains("Translate from English") == true)
                let reply = Data(#"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"第一行\n"},{"type":"output_text","text":"第二行"}]}]}"#.utf8)
                #expect(try OnlineTranslationService.result(from: reply, status: 200, apiProtocol: apiProtocol) == "第一行\n第二行")
            } else {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "x-api-key") == "fixture-key")
                #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
                #expect(body["max_tokens"] as? Int == 4096)
                #expect(body["messages"] as? [[String: String]] == [["role": "user", "content": job.text]])
                #expect((body["system"] as? String)?.contains("Translate from English") == true)
                let reply = Data(#"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":"私有内容"},{"type":"text","text":"第一行\n"},{"type":"text","text":"第二行"}]}"#.utf8)
                #expect(try OnlineTranslationService.result(from: reply, status: 200, apiProtocol: apiProtocol) == "第一行\n第二行")
            }
        }
    }

    @Test func incompleteOrRefusedModelRepliesAreNotShownAsTranslations() {
        let fixtures: [(ModelTranslationProtocol, String, String)] = [
            (.chatCompletions, #"{"choices":[{"finish_reason":"length","message":{"content":"部分译文"}}]}"#,
             #"{"choices":[{"message":{"refusal":"拒绝"}}]}"#),
            (.responses, #"{"status":"incomplete","output":[]}"#,
             #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"拒绝"}]}]}"#),
            (.messages, #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"部分译文"}]}"#,
             #"{"stop_reason":"refusal","content":[{"type":"text","text":"拒绝"}]}"#),
        ]
        for (apiProtocol, incomplete, refused) in fixtures {
            #expect(throws: OnlineTranslationError.incomplete) {
                try OnlineTranslationService.result(from: Data(incomplete.utf8), status: 200, apiProtocol: apiProtocol)
            }
            #expect(throws: OnlineTranslationError.refused) {
                try OnlineTranslationService.result(from: Data(refused.utf8), status: 200, apiProtocol: apiProtocol)
            }
            #expect(throws: OnlineTranslationError.emptyResult) {
                try OnlineTranslationService.result(from: Data("{}".utf8), status: 200, apiProtocol: apiProtocol)
            }
        }
    }

    @Test func ChineseLanguageChoicesPreserveTheWritingSystem() {
        #expect(TranslationLanguages.identifier(target) == "zh-Hans")
        #expect(TranslationLanguages.identifier(.init(identifier: "zh-TW")) == "zh-Hant")
    }

    @Test func deepLUsesTheKeyTierAndRoleSpecificLanguageVariants() throws {
        let auto = TranslationJob(text: "Translate this", source: nil, target: .init(identifier: "zh-Hant"), engineID: .builtIn(.deepL))
        let free = try DeepLTranslation.request(for: auto, key: "mock:fx")
        #expect(free.url?.host == "api-free.deepl.com")
        #expect(free.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key mock:fx")
        let autoData = try #require(free.httpBody)
        let autoBody = try #require(try JSONSerialization.jsonObject(with: autoData) as? [String: Any])
        #expect(autoBody["text"] as? [String] == [auto.text])
        #expect(autoBody["source_lang"] == nil)
        #expect(autoBody["target_lang"] as? String == "ZH-HANT")

        let explicit = TranslationJob(text: "您好", source: .init(identifier: "zh-Hant"),
                                      target: .init(identifier: "en-GB"), engineID: .builtIn(.deepL))
        let pro = try DeepLTranslation.request(for: explicit, key: "mock")
        #expect(pro.url?.host == "api.deepl.com")
        let proData = try #require(pro.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: proData) as? [String: Any])
        #expect(body["source_lang"] as? String == "ZH")
        #expect(body["target_lang"] as? String == "EN-GB")
        #expect(try DeepLTranslation.result(from: Data(#"{"translations":[{"text":"Hello"}]}"#.utf8), status: 200) == "Hello")
        #expect(throws: OnlineTranslationError.quota) { try DeepLTranslation.result(from: Data(), status: 456) }
    }

    @Test func deepLWithoutCredentialsUsesTheOneshotEndpoint() throws {
        let job = TranslationJob(text: "您好", source: .init(identifier: "zh-Hant"),
                                 target: .init(identifier: "en-GB"), engineID: .builtIn(.deepL))
        let request = DeepLWebTranslation.request(for: job, appVersion: "26.60",
                                                  instanceID: "instance", sessionID: "session")
        #expect(request.url?.absoluteString == "https://oneshot-free.www.deepl.com/v1/translate")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "None")
        #expect(request.value(forHTTPHeaderField: "x-app-instance-id") == "instance")
        #expect(request.value(forHTTPHeaderField: "x-app-session-id") == "session")
        let bodyData = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["text"] as? [String] == ["您好"])
        #expect(body["source_lang"] as? String == "zh")
        #expect(body["target_lang"] as? String == "en-GB")
        #expect(body["usage_type"] as? String == "translate")
        let application = try #require(body["app_information"] as? [String: Any])
        #expect(application["os"] as? String == "iOS")
        #expect(application["app_version"] as? String == "26.60")
        #expect(application["instance_id"] as? String == "instance")

        let automatic = TranslationJob(text: "apple", source: nil, target: target, engineID: .builtIn(.deepL))
        let automaticRequest = DeepLWebTranslation.request(for: automatic, appVersion: "26.60",
                                                           instanceID: "instance", sessionID: "session")
        let automaticData = try #require(automaticRequest.httpBody)
        let automaticBody = try #require(JSONSerialization.jsonObject(with: automaticData) as? [String: Any])
        #expect(automaticBody["source_lang"] == nil)
        #expect(automaticBody["target_lang"] as? String == "zh-Hans")

        #expect(try DeepLWebTranslation.result(from: Data(#"{"translations":[{"text":"你好"}]}"#.utf8), status: 200) == "你好")
        #expect(throws: OnlineTranslationError.rateLimited) { try DeepLWebTranslation.result(from: Data(), status: 429) }
        #expect(throws: OnlineTranslationError.quota) { try DeepLWebTranslation.result(from: Data(), status: 456) }
    }

    @Test func youdaoWithoutCredentialsUsesSignedWebEndpoints() async throws {
        let key = YoudaoWebTranslation.Key(secretKey: "secret", aesKey: "test-aes-key", aesIv: "test-aes-iv")
        let entry = Data(#"""
            {"ec":{"exam_type":["CET4","考研"],"word":{"return-phrase":"run into","usphone":"rʌn","ukphone":"rʌn UK",
            "trs":[{"pos":"v.","tran":"偶然遇见"}],"wfs":[{"wf":{"name":"过去式","value":"ran into"}}]}},
            "web_trans":{"web-translation":[{"key":"run into trouble","trans":[{"value":"遇到麻烦"}]},
            {"key":"Run Into","trans":[{"value":"重复词条"}]}]}}
            """#.utf8)
        let word = TranslationJob(text: "run into", source: .init(identifier: "en"), target: target, engineID: .builtIn(.youdao))
        let probe = YoudaoWebProbe(dictionaryReply: entry)
        let output = try await YoudaoWebTranslation.translate(word, send: probe.send, key: key)
        let dictionary = try #require(output.dictionary)
        #expect(dictionary.word == "run into")
        #expect(dictionary.definitions == ["v. 偶然遇见"])
        #expect(dictionary.pronunciation.map(\.language) == ["en-US", "en-GB"])
        #expect(dictionary.forms == [.init(label: "过去式", text: "ran into")])
        #expect(dictionary.tags == ["CET4", "考研"])
        #expect(dictionary.phrases == [.init(label: "run into trouble", text: "遇到麻烦")])
        #expect(dictionary.sourceURL?.host == "dict.youdao.com")
        #expect(await probe.paths.contains("/jsonapi_s"))
        let dictionaryForm = try #require(await probe.forms.first { $0.contains("keyfrom=webfanyi.webmain") })
        #expect(dictionaryForm.contains("q=run%20into"))
        #expect(dictionaryForm.contains("le=en"))
        #expect(dictionaryForm.contains("client=webmain"))
        #expect(dictionaryForm.contains("sign="))

        let missing = YoudaoWebProbe(dictionaryReply: Data("{}".utf8))
        let fallback = try await YoudaoWebTranslation.translate(word, send: missing.send, key: key)
        #expect(fallback == TranslationOutput(text: "你好"))
        #expect(await Set(missing.paths) == ["/jsonapi_s", "/webtranslate"])

        let sentence = TranslationJob(text: "This is a test? a+b&c=d", source: .init(identifier: "en"),
                                      target: .init(identifier: "ja"), engineID: .builtIn(.youdao))
        let direct = YoudaoWebProbe(dictionaryReply: Data())
        let result = try await YoudaoWebTranslation.translate(sentence, send: direct.send, key: key)
        #expect(result == TranslationOutput(text: "你好"))
        #expect(await direct.paths == ["/webtranslate"])
        let translationForm = try #require(await direct.forms.first)
        #expect(translationForm.contains("i=This%20is%20a%20test%3F%20a%2Bb%26c%3Dd"))
        #expect(translationForm.contains("from=en"))
        #expect(translationForm.contains("to=ja"))
        #expect(translationForm.contains("dictResult=false"))
    }

    @Test func youdaoWebKeyRequestUsesTheCurrentSignature() throws {
        let request = YoudaoWebTranslation.keyRequest(timestamp: "1700000000000")
        let url = try #require(request.url)
        #expect(url.host == "dict.youdao.com")
        #expect(url.path == "/webtranslate/key")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(values["keyid"] == "webfanyi-key-getter-2025")
        #expect(values["appVersion"] == "12.0.0")
        #expect(values["mysticTime"] == "1700000000000")
        #expect(values["sign"] == "9c5bf90157ff18d57f0c4a0b7c4afbdb")
        #expect(values["pointParam"] == "client,mysticTime,product")
        let reply = Data(#"{"data":{"secretKey":"s","aesKey":"k","aesIv":"i"},"code":0,"msg":"OK"}"#.utf8)
        let key = try YoudaoWebTranslation.keyResult(from: reply, status: 200)
        #expect(key.secretKey == "s" && key.aesKey == "k" && key.aesIv == "i")
        #expect(throws: OnlineTranslationError.server) { try YoudaoWebTranslation.keyResult(from: Data(#"{"code":1}"#.utf8), status: 200) }
    }

    @Test func youdaoSignsLongInputAndFormEncodesLiteralPlus() throws {
        let application = YoudaoTranslation.Application(id: "test", secret: "secret")
        #expect(YoudaoTranslation.signature(text: "12345678901234567890123", application: application,
                                            salt: "salt", timestamp: "1700000000") ==
                "089c5351405f3363143d73f6c0e5566d1e6e5e328aa6dec155a68edddd264d41")
        let job = TranslationJob(text: "a+b & 中文", source: nil, target: target, engineID: .builtIn(.youdao))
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
        let word = TranslationJob(text: "apple", source: nil, target: target, engineID: .builtIn(.youdao))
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

        let phrase = TranslationJob(text: "run into", source: nil, target: target, engineID: .builtIn(.youdao))
        let found = YoudaoProbe(dictionaryReply: #"{"errorCode":"0","result":[{"ec":{"isWord":true,"basic":{"explains":[{"pos":"","text":null,"trans":"遇到"}]}}}]}"#)
        let phraseResult = try await YoudaoTranslation.translate(phrase, credentials: credentials, send: found.send)
        #expect(phraseResult.dictionary?.definitions == ["遇到"])
        let missed = YoudaoProbe(dictionaryReply: #"{"errorCode":"120"}"#)
        #expect(try await YoudaoTranslation.translate(phrase, credentials: credentials, send: missed.send) == TranslationOutput(text: "译文"))
        #expect(await missed.paths == ["/v2/dict", "/api"])

        let sentence = TranslationJob(text: "I ran into a problem.", source: nil, target: target, engineID: .builtIn(.youdao))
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
        let frame = TranslationController.frame(in: display, anchor: selection, pointer: .zero)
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
    /// `{"code":0,"translateResult":[[{"tgt":"你好","src":"hello"}]]}` encrypted with
    /// MD5("test-aes-key") / MD5("test-aes-iv") using AES-128-CBC.
    private let translationReply = "Ui95AJw68Q_F99IuSGQgqgCk6h47wra2igbNKQ7sfjl3N1uJgngeAjdBKC2JSH2YdU0HSHaf7JHiwpauAwCSgg"
    private(set) var paths: [String] = []
    private(set) var forms: [String] = []

    init(dictionaryReply: Data) { self.dictionaryReply = dictionaryReply }

    func send(_ request: URLRequest) async -> (Data, Int?) {
        let path = request.url?.path ?? ""
        paths.append(path)
        if let body = request.httpBody { forms.append(String(decoding: body, as: UTF8.self)) }
        switch path {
        case "/jsonapi_s":
            return (dictionaryReply, 200)
        case "/webtranslate":
            return (Data(translationReply.utf8), 200)
        default:
            return (Data(#"{"data":{"secretKey":"s","aesKey":"test-aes-key","aesIv":"test-aes-iv"},"code":0}"#.utf8), 200)
        }
    }
}
