import CommonCrypto
import CryptoKit
import Foundation
import NaturalLanguage

/// Keyless Youdao translation and dictionary lookups through the endpoints the
/// web client uses. Requests are signed with a short-lived web key and the
/// translation payload is AES encrypted.
enum YoudaoWebTranslation {
    struct Key: Decodable, Sendable {
        let secretKey: String
        let aesKey: String
        let aesIv: String
    }

    private struct KeyResponse: Decodable {
        let data: Key?
        let code: Int
    }

    private struct TranslationResponse: Decodable {
        struct Line: Decodable { let tgt: String }
        let code: Int
        let translateResult: [[Line]]?
    }

    private static let keyEndpoint = URL(string: "https://dict.youdao.com/webtranslate/key")!
    private static let translateEndpoint = URL(string: "https://dict.youdao.com/webtranslate")!
    private static let dictionaryEndpoint = URL(string: "https://dict.youdao.com/jsonapi_s?doctype=json&jsonversion=4")!

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let referer = "https://fanyi.youdao.com/"

    private static let keyID = "webfanyi-key-getter-2025"
    private static let keySecret = "yU5nT5dK3eZ1pI4j"
    private static let dictionarySecret = "t2he2k4m2g6QKRigK0KAmSpXKgAezywG"
    private static let dictionaryKeyfrom = "webfanyi.webmain"
    private static let dictionaryClient = "webmain"
    private static let client = "fanyideskweb"
    private static let product = "webfanyi"
    private static let appVersion = "12.0.0"
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func translate(_ job: TranslationJob,
                          send: @Sendable (URLRequest) async throws -> (Data, Int?) = TranslationHTTP.send,
                          key: Key? = nil) async throws -> TranslationOutput {
        if let lookup = dictionaryLookup(for: job) {
            async let dictionary = dictionaryEntry(for: lookup, send: send)
            async let translation = translatedText(for: job, key: key, send: send)
            if let entry = try? await dictionary { return TranslationOutput(dictionary: entry) }
            return TranslationOutput(text: try await translation)
        }
        return TranslationOutput(text: try await translatedText(for: job, key: key, send: send))
    }

    // MARK: Requests

    static func keyRequest(timestamp: String = currentTimestamp()) -> URLRequest {
        var components = URLComponents(url: keyEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = ([("keyid", keyID)] + commonParameters(timestamp: timestamp, key: keySecret))
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.httpMethod = "GET"
        return authorized(request)
    }

    static func translationRequest(for job: TranslationJob, key: Key,
                                   timestamp: String = currentTimestamp()) -> URLRequest {
        var items: [(String, String)] = [
            ("i", job.text),
            ("from", job.source.map(YoudaoTranslation.languageCode) ?? "auto"),
            ("to", YoudaoTranslation.languageCode(job.target)),
            ("dictResult", "false"),
            ("keyid", "webfanyi"),
        ]
        items += commonParameters(timestamp: timestamp, key: key.secretKey)
        return formRequest(endpoint: translateEndpoint, items: items)
    }

    static func dictionaryRequest(for lookup: (text: String, language: String),
                                  timestamp: String = currentTimestamp()) -> URLRequest {
        let stamp = String((lookup.text + dictionaryKeyfrom).utf16.count % 10)
        let nonce = timestamp + stamp
        let digest = md5Hex(lookup.text + dictionaryKeyfrom)
        let sign = md5Hex(dictionaryClient + lookup.text + nonce + dictionarySecret + digest)
        return formRequest(endpoint: dictionaryEndpoint, items: [
            ("q", lookup.text),
            ("le", lookup.language),
            ("t", nonce),
            ("client", dictionaryClient),
            ("sign", sign),
            ("keyfrom", dictionaryKeyfrom),
        ])
    }

    /// The web client signs `client&mysticTime&product` with the active key.
    private static func commonParameters(timestamp: String, key: String) -> [(String, String)] {
        let sign = md5Hex("client=\(client)&mysticTime=\(timestamp)&product=\(product)&key=\(key)")
        return [
            ("client", client),
            ("product", product),
            ("appVersion", appVersion),
            ("vendor", "web"),
            ("pointParam", "client,mysticTime,product"),
            ("mysticTime", timestamp),
            ("keyfrom", "fanyi.web"),
            ("mid", "1"),
            ("screen", "1"),
            ("model", "1"),
            ("network", "wifi"),
            ("abtest", "0"),
            ("yduuid", "abcdefg"),
            ("sign", sign),
        ]
    }

    private static func formRequest(endpoint: URL, items: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(items.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
        return authorized(request)
    }

    private static func formEncode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        return request
    }

    // MARK: Results

    static func keyResult(from data: Data, status: Int?) throws -> Key {
        try TranslationHTTP.validate(status)
        guard let response = try? JSONDecoder().decode(KeyResponse.self, from: data),
              response.code == 0, let key = response.data else { throw OnlineTranslationError.server }
        return key
    }

    static func translationResult(from data: Data, key: Key) throws -> String {
        guard let plain = decrypt(payload(from: data), key: key) else { throw OnlineTranslationError.server }
        guard let response = try? JSONDecoder().decode(TranslationResponse.self, from: plain),
              response.code == 0 else { throw OnlineTranslationError.server }
        let lines = (response.translateResult ?? [])
            .map { $0.map(\.tgt).joined() }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !lines.isEmpty else { throw OnlineTranslationError.emptyResult }
        return lines.joined(separator: "\n")
    }

    static func dictionaryEntry(from data: Data, word: String, language: String) throws -> TranslationDictionaryEntry? {
        guard let response = try? JSONDecoder().decode(DictionaryResponse.self, from: data) else { return nil }
        var title = word
        var definitions: [String] = []
        var pronunciation: [TranslationDictionaryEntry.Pronunciation] = []
        var tags: [String] = []
        var forms: [TranslationDictionaryEntry.Detail] = []

        if let entry = response.ec?.word {
            title = entry.returnPhrase ?? word
            definitions = (entry.trs ?? []).compactMap { line(for: $0.pos, $0.tran) }
            forms = (entry.wfs ?? []).compactMap { form in
                guard let name = form.wf?.name, let value = form.wf?.value, !name.isEmpty, !value.isEmpty else { return nil }
                return .init(label: name, text: value)
            }
            tags = response.ec?.examType ?? []
            pronunciation = [(entry.usphone, "美", "en-US"), (entry.ukphone, "英", "en-GB")].compactMap { phonetic, label, voice in
                guard let phonetic, !phonetic.isEmpty else { return nil }
                return .init(label: label, phonetic: phonetic, language: voice)
            }
        } else if let entry = response.ce?.word {
            definitions = (entry.trs ?? []).compactMap { line(for: $0.text, $0.tran) }
            if let phone = entry.phone, !phone.isEmpty {
                pronunciation = [.init(label: "拼音", phonetic: phone, language: "zh-CN")]
            }
        }
        guard !definitions.isEmpty else { return nil }

        var seen = Set([title.lowercased()])
        let phrases = (response.web?.items ?? []).compactMap { item -> TranslationDictionaryEntry.Detail? in
            guard let key = item.key, !key.isEmpty, seen.insert(key.lowercased()).inserted else { return nil }
            let meanings = (item.trans ?? []).compactMap(\.value).filter { !$0.isEmpty }
            guard !meanings.isEmpty else { return nil }
            return .init(label: key, text: meanings.joined(separator: "；"))
        }
        return TranslationDictionaryEntry(
            word: title, language: TranslationDictionaryEntry.voiceLanguage(language),
            definitions: definitions, pronunciation: pronunciation, tags: tags, forms: forms,
            phrases: Array(phrases.prefix(6)), sourceURL: dictionaryPageURL(word: title, language: language)
        )
    }

    private static func line(for head: String?, _ body: String?) -> String? {
        let text = [head, body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static func dictionaryPageURL(word: String, language: String) -> URL? {
        var components = URLComponents(string: "https://dict.youdao.com/result")
        components?.queryItems = [URLQueryItem(name: "word", value: word),
                                  URLQueryItem(name: "lang", value: language)]
        return components?.url
    }

    // MARK: Dictionary lookup

    static func dictionaryLookup(for job: TranslationJob) -> (text: String, language: String)? {
        let text = job.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 48,
              text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?。！？；;，,").union(.newlines)) == nil,
              text.split(whereSeparator: \.isWhitespace).count <= 4 else { return nil }
        let supported = ["en", "ja", "fr", "ko"]
        guard let source = job.source ?? detectedLanguage(for: text) else { return nil }
        let sourceCode = YoudaoTranslation.languageCode(source)
        let targetCode = YoudaoTranslation.languageCode(job.target)
        if sourceCode.hasPrefix("zh") {
            return supported.contains(targetCode) ? (text, targetCode) : nil
        }
        if targetCode.hasPrefix("zh") {
            return supported.contains(sourceCode) ? (text, sourceCode) : nil
        }
        return nil
    }

    private static func detectedLanguage(for text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .japanese, .korean, .french,
                                          .simplifiedChinese, .traditionalChinese]
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    // MARK: Networking

    private static func translatedText(for job: TranslationJob, key: Key?,
                                       send: @Sendable (URLRequest) async throws -> (Data, Int?)) async throws -> String {
        let resolved: Key
        if let key {
            resolved = key
        } else {
            resolved = try await KeyStore.shared.key(send: send)
        }
        let (data, status) = try await send(translationRequest(for: job, key: resolved))
        try TranslationHTTP.validate(status)
        return try translationResult(from: data, key: resolved)
    }

    private static func dictionaryEntry(for lookup: (text: String, language: String),
                                        send: @Sendable (URLRequest) async throws -> (Data, Int?))
        async throws -> TranslationDictionaryEntry? {
        let (data, status) = try await send(dictionaryRequest(for: lookup))
        try TranslationHTTP.validate(status)
        return try dictionaryEntry(from: data, word: lookup.text, language: lookup.language)
    }

    /// Web keys are valid for longer than a lookup, so reuse them briefly to
    /// avoid paying for the extra round trip on every translation.
    actor KeyStore {
        static let shared = KeyStore()

        private let lifetime: TimeInterval = 10 * 60
        private var cached: (key: Key, at: Date)?

        func key(send: @Sendable (URLRequest) async throws -> (Data, Int?)) async throws -> Key {
            if let cached, Date().timeIntervalSince(cached.at) < lifetime { return cached.key }
            let (data, status) = try await send(keyRequest())
            let key = try keyResult(from: data, status: status)
            cached = (key, Date())
            return key
        }
    }

    // MARK: Encoding

    private static func currentTimestamp() -> String {
        String(Int(Date().timeIntervalSince1970 * 1000))
    }

    private static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func md5(_ text: String) -> Data {
        Data(Insecure.MD5.hash(data: Data(text.utf8)))
    }

    private static func payload(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let value = object["data"] as? String {
            return value
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decrypt(_ cipher: String, key: Key) -> Data? {
        var base64 = cipher.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return aesDecrypt(data, key: md5(key.aesKey), iv: md5(key.aesIv))
    }

    private static func aesDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        let capacity = data.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var length = 0
        let status = data.withUnsafeBytes { input in
            key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                            input.baseAddress, data.count, &output, capacity, &length)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(length))
    }

    static func dictionaryURL(word: String, dictionary: String) -> URL? {
        guard let encodedWord = word.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        let language: String
        switch dictionary {
        case "ec", "ce": language = "eng"
        case "jc", "cj": language = "jap"
        case "kc", "ck": language = "ko"
        default: return nil
        }
        return URL(string: "https://dict.youdao.com/w/\(language)/\(encodedWord)/")
    }

    // MARK: Dictionary payload

    private struct DictionaryResponse: Decodable {
        struct Tr: Decodable {
            let pos: String?
            let tran: String?
        }

        struct ChineseTr: Decodable {
            let text: String?
            let tran: String?

            enum CodingKeys: String, CodingKey {
                case text = "#text"
                case tran = "#tran"
            }
        }

        struct WordForm: Decodable {
            struct Value: Decodable {
                let name: String?
                let value: String?
            }
            let wf: Value?
        }

        struct Word: Decodable {
            let returnPhrase: String?
            let trs: [Tr]?
            let wfs: [WordForm]?
            let usphone: String?
            let ukphone: String?

            enum CodingKeys: String, CodingKey {
                case returnPhrase = "return-phrase"
                case trs, wfs, usphone, ukphone
            }
        }

        struct ChineseWord: Decodable {
            let trs: [ChineseTr]?
            let phone: String?
        }

        struct Ec: Decodable {
            let examType: [String]?
            let word: Word?

            enum CodingKeys: String, CodingKey {
                case examType = "exam_type"
                case word
            }
        }

        struct Ce: Decodable {
            let word: ChineseWord?
        }

        struct WebTrans: Decodable {
            struct Item: Decodable {
                struct Translation: Decodable { let value: String? }
                let key: String?
                let trans: [Translation]?
            }
            let items: [Item]?

            enum CodingKeys: String, CodingKey {
                case items = "web-translation"
            }
        }

        let ec: Ec?
        let ce: Ce?
        let web: WebTrans?

        enum CodingKeys: String, CodingKey {
            case ec, ce
            case web = "web_trans"
        }
    }
}
