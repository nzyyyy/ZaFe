import AppKit
import Testing
@testable import ZaFeKit

@MainActor
struct TranslationTests {
    private let target = Locale.Language(identifier: "zh-Hans")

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

    @Test func onlineEntriesWaitForSubmissionAndSendTheEditedText() async throws {
        let probe = TranslationProbe()
        let model = TranslationModel { job, _ in await probe.translate(job) }
        let service = try #require(OnlineTranslationService(baseURL: "https://example.test/v1", model: "test-model"))

        for origin in [TranslationOrigin.clipboard, .selection] {
            model.begin(origin, text: "Private draft", target: target, engine: .online)
            #expect(model.job == nil)
            #expect(model.text == "Private draft")
        }
        #expect(await probe.texts.isEmpty)

        model.text = "Approved\ntranslation"
        model.submit(onlineService: service)
        model.submit(onlineService: service)
        for _ in 0..<100 where model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result == "译文")
        #expect(await probe.texts == ["Approved\ntranslation"])
    }

    @Test func editsEngineChangesAndClosingInvalidateOlderResults() throws {
        let model = TranslationModel()
        model.begin(.input, text: "", target: target, engine: .apple)
        #expect(!model.canSubmit)
        model.begin(.clipboard, text: "First", target: target, engine: .apple)
        let first = try #require(model.job)
        model.text = "Second"
        #expect(model.job == nil)
        model.submit(onlineService: nil)
        let second = try #require(model.job)
        model.complete(first, text: "过期")
        #expect(model.result == nil)
        #expect(model.job == second)
        model.complete(second, text: "第二段")
        #expect(model.result == "第二段")
        model.target = .init(identifier: "ja")
        #expect(model.result == nil)
        model.submit(onlineService: nil)
        let third = try #require(model.job)
        model.engine = .online
        model.complete(third, text: "過去の結果")
        #expect(model.result == nil)
        #expect(model.job == nil)
        model.reset()
        #expect(model.text.isEmpty)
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

    @Test func placementPrefersClearAreaBesideTheSelectionAndClampsSecondaryDisplay() {
        let display = CGRect(x: -1200, y: 120, width: 1200, height: 760)
        let selection = CGRect(x: -230, y: 140, width: 195, height: 28)
        let frame = TranslationController.frame(in: display, anchor: selection, pointer: .zero, compact: false)
        #expect(display.insetBy(dx: 8, dy: 8).contains(frame))
        #expect(frame.minY >= selection.maxY)
        #expect(!frame.intersects(selection))
    }
}

private actor TranslationProbe {
    private(set) var texts: [String] = []

    func translate(_ job: TranslationJob) -> String {
        texts.append(job.text)
        return "译文"
    }
}
