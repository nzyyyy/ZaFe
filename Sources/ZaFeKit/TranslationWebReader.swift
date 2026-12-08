import WebKit

struct TranslationWebPage: Sendable {
    struct Input: Sendable {
        let text: String
        let source: String
        let target: String
    }

    let url: URL
    var input: Input?

    var isDeepL: Bool { url.host == "www.deepl.com" }
    var outputSelector: String {
        isDeepL ? "[data-testid='translator-target-input'] [data-content], [data-testid='translator-target-input'] textarea" :
            "#js_fanyi_output_resultOutput"
    }

    static func encodeComponent(_ text: String) -> String? {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        ))
    }
}

@MainActor
final class TranslationWebReader: NSObject, WKNavigationDelegate {
    private let host: String
    private var failed = false

    private init(host: String) {
        self.host = host
    }

    static func translate(_ page: TranslationWebPage) async throws -> String {
        try Task.checkCancellation()
        guard let host = page.url.host else { throw OnlineTranslationError.webUnavailable }
        let reader = TranslationWebReader(host: host)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.navigationDelegate = reader
        webView.load(URLRequest(url: page.url, timeoutInterval: 20))
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
        }

        let deadline = ContinuousClock.now + .seconds(25)
        var prepared = page.input == nil
        var candidate: String?
        var lastChange = ContinuousClock.now
        while ContinuousClock.now < deadline, !reader.failed {
            try Task.checkCancellation()
            if webView.url?.host == host {
                if !prepared, let input = page.input {
                    prepared = (try? await webView.callAsyncJavaScript(
                        page.isDeepL ? deepLSetup : youdaoSetup,
                        arguments: ["host": host, "source": input.source, "target": input.target, "text": input.text],
                        in: nil, contentWorld: .defaultClient
                    )) as? Bool == true
                }
                if prepared {
                    let text = try? await translatedText(in: webView, page: page)
                    if text != candidate {
                        candidate = text
                        lastChange = .now
                    } else if let text, ContinuousClock.now - lastChange >= .milliseconds(800) {
                        return text
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw OnlineTranslationError.webUnavailable
    }

    static func translatedText(in webView: WKWebView, page: TranslationWebPage) async throws -> String? {
        let value = try await webView.callAsyncJavaScript(
            """
            if (location.hostname !== host) return null;
            const field = document.querySelector(selector);
            if (!field || field.closest('[aria-busy="true"]')) return null;
            const text = (field.value ?? field.innerText ?? '').trim();
            return text || null;
            """, arguments: ["host": page.url.host ?? "", "selector": page.outputSelector], in: nil, contentWorld: .defaultClient
        )
        return value as? String
    }

    private static let youdaoSetup = """
        if (location.hostname !== host) return false;
        const editor = document.getElementById('js_fanyi_input');
        if (!editor) return false;
        const step = globalThis.zafeTranslationStep ?? 0;
        const choose = code => Array.from(document.querySelectorAll('.languageInterface [data-code]'))
            .find(option => option.dataset.code === code && option.getClientRects().length);
        const action = ({
            0: () => document.querySelector('.languageSelector .lanFrom-container'),
            1: () => choose(source),
            2: () => document.querySelector('.languageSelector .lanTo-container'),
            3: () => choose(target)
        })[step];
        if (action) {
            const control = action();
            if (control) {
                control.click();
                globalThis.zafeTranslationStep = step + 1;
            }
            return false;
        }
        if (step === 4) {
            if (!editor.isContentEditable) return false;
            editor.innerText = text;
            editor.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText' }));
            globalThis.zafeTranslationStep = 5;
        }
        return true;
        """

    private static let deepLSetup = """
        if (location.hostname !== host) return false;
        const editor = document.querySelector('[data-testid="translator-source-input"] [contenteditable="true"]');
        if (!editor) return false;
        const step = globalThis.zafeTranslationStep ?? 0;
        if (step === 0) {
            const prefix = 'translator-lang-option-';
            const options = [...document.querySelectorAll('[data-testid^="' + prefix + '"]')];
            const code = option => option.dataset.testid.slice(prefix.length).toLowerCase();
            const option = options.find(option => code(option) === target) ??
                options.find(option => code(option).startsWith(target + '-'));
            if (option) {
                option.click();
                globalThis.zafeTranslationStep = 1;
            } else {
                const button = document.querySelector('[data-testid="translator-target-lang-btn"]');
                if (button?.getAttribute('aria-expanded') !== 'true') button?.click();
            }
            return false;
        }
        if (step === 1) {
            editor.focus();
            if (!document.execCommand('insertText', false, text)) {
                editor.innerText = text;
                editor.dispatchEvent(new InputEvent('input', { data: text, bubbles: true, inputType: 'insertText' }));
            }
            globalThis.zafeTranslationStep = 2;
        }
        return true;
        """

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame != nil else { return .cancel }
        if action.targetFrame?.isMainFrame == false { return .allow }
        guard let url = action.request.url, url.scheme == "https", url.host == host else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed = true
    }
}
