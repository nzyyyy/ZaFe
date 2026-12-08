import CryptoKit
import Foundation
import NaturalLanguage

enum DeepLTranslation {
    static let credentialAccount = URL(string: "https://api.deepl.com/v2/translate")!

    private struct Request: Encodable {
        let text: [String]
        let source_lang: String?
        let target_lang: String
    }

    private struct Response: Decodable {
        struct Translation: Decodable { let text: String }
        let translations: [Translation]
    }

    static func request(for job: TranslationJob, key: String) throws -> URLRequest {
        let endpoint = key.hasSuffix(":fx") ? URL(string: "https://api-free.deepl.com/v2/translate")! : credentialAccount
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        let body = Request(text: [job.text], source_lang: job.source.map { languageCode($0, isTarget: false) },
                           target_lang: languageCode(job.target, isTarget: true))
        request.httpBody = try JSONEncoder().encode(body)
        if (request.httpBody?.count ?? 0) > 128 * 1024 { throw OnlineTranslationError.textTooLong }
        return request
    }

    static func translate(_ job: TranslationJob) async throws -> String {
        let key = try TranslationKeychain.read(for: credentialAccount)
        let (data, status) = try await TranslationHTTP.send(request(for: job, key: key))
        return try result(from: data, status: status)
    }

    static func webPage(for job: TranslationJob) throws -> TranslationWebPage {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "www.deepl.com"
        address.path = "/en/translator"
        let target = languageCode(job.target, isTarget: true).lowercased()
        guard let source = job.source else {
            guard let url = address.url else { throw OnlineTranslationError.server }
            return TranslationWebPage(url: url, input: .init(text: job.text, source: "autodetect", target: target))
        }
        let escapedText = job.text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "/", with: "\\/")
            .replacingOccurrences(of: "|", with: "\\|")
        guard let encodedText = TranslationWebPage.encodeComponent(escapedText) else { throw OnlineTranslationError.server }
        address.percentEncodedFragment = "\(languageCode(source, isTarget: false).lowercased())/\(target)/\(encodedText)"
        guard let url = address.url else { throw OnlineTranslationError.server }
        return TranslationWebPage(url: url)
    }

    static func result(from data: Data, status: Int?) throws -> String {
        switch status {
        case 400: throw OnlineTranslationError.unsupportedLanguages
        case 413: throw OnlineTranslationError.textTooLong
        case 456: throw OnlineTranslationError.quota
        default: try TranslationHTTP.validate(status)
        }
        guard let translation = (try? JSONDecoder().decode(Response.self, from: data))?.translations.first?.text else {
            throw OnlineTranslationError.emptyResult
        }
        return translation
    }

    private static func languageCode(_ language: Locale.Language, isTarget: Bool) -> String {
        let id = TranslationLanguages.identifier(language).uppercased()
        let base = language.languageCode?.identifier.uppercased() ?? id
        switch base {
        case "EN": return isTarget ? (language.region?.identifier == "GB" ? "EN-GB" : "EN-US") : base
        case "PT": return isTarget ? (language.region?.identifier == "PT" ? "PT-PT" : "PT-BR") : base
        case "ZH": return isTarget ? id : base
        case "NO": return "NB"
        case "FIL": return "TL"
        case "FR" where isTarget && language.region?.identifier == "CA": return "FR-CA"
        case "DE" where isTarget && language.region?.identifier == "CH": return "DE-CH"
        case "ES" where isTarget && language.region?.identifier == "419": return "ES-419"
        default: return base
        }
    }
}

enum YoudaoTranslation {
    struct Application: Codable, Sendable {
        let id: String
        let secret: String
    }

    struct Credentials: Codable, Sendable {
        let translation: Application
        let dictionary: Application?
    }

    private struct TranslationResponse: Decodable {
        let errorCode: String
        let translation: [String]?
    }

    private struct DictionaryResponse: Decodable {
        struct Entry: Decodable {
            let basic: Basic?
            let wordNet: [WordNet]?
            let idiom: Meaning?
            let isWord: Bool?
            let returnPhrase: [String]?
            let phrases: [Phrase]?
            let web: [Phrase]?
        }

        struct Phrase: Decodable { let phrase: String; let meanings: [String] }

        struct Basic: Decodable {
            struct Phonetic: Decodable { let phonetic: String }
            struct Form: Decodable { let name: String; let value: String }
            struct Definition: Decodable {
                let text: String?
                let trans: String?
                let pos: String?
                let explain: [Meaning]?

                var lines: [String] {
                    if let explain {
                        return explain.map { [pos, $0.meaning].compactMap { $0 }.joined(separator: " ") }
                    }
                    guard text?.isEmpty == false || trans?.isEmpty == false else { return [] }
                    return [[pos, text, trans].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")]
                }
            }

            let phonetic: String?
            let usPhonetic: String?
            let ukPhonetic: String?
            let phonetics: [Phonetic]?
            let explains: [Definition]?
            let examType: [String]?
            let wordFormats: [Form]?
        }

        struct Meaning: Decodable { let meaning: String }

        struct WordNet: Decodable {
            let phonetic: String?
            let meanings: [Meaning]
        }

        let errorCode: String
        let result: [[String: Entry]]?
    }

    private static let endpoint = URL(string: "https://openapi.youdao.com/api")!
    private static let dictionaryEndpoint = URL(string: "https://openapi.youdao.com/v2/dict")!

    static func credentials() throws -> Credentials {
        let stored = try TranslationKeychain.read(for: endpoint)
        return try JSONDecoder().decode(Credentials.self, from: Data(stored.utf8))
    }

    static func save(_ credentials: Credentials) throws {
        let encoded = try JSONEncoder().encode(credentials)
        try TranslationKeychain.save(String(decoding: encoded, as: UTF8.self), for: endpoint)
    }

    static func translate(_ job: TranslationJob) async throws -> TranslationOutput {
        try await translate(job, credentials: credentials(), send: TranslationHTTP.send)
    }

    static func translate(_ job: TranslationJob, credentials: Credentials,
                          send: @Sendable (URLRequest) async throws -> (Data, Int?)) async throws -> TranslationOutput {
        if let application = credentials.dictionary, let lookup = dictionaryLookup(for: job) {
            do {
                let request = signedRequest(endpoint: dictionaryEndpoint, text: lookup.text,
                                            fields: ["langType": lookup.source, "dicts": lookup.dictionary],
                                            application: application)
                let (data, status) = try await send(request)
                if let entry = try dictionaryResult(from: data, status: status, dictionary: lookup.dictionary,
                                                    word: lookup.text, source: lookup.source) {
                    return TranslationOutput(dictionary: entry)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // A failed dictionary lookup can still yield a translation.
            }
        }
        try Task.checkCancellation()
        let (data, status) = try await send(translationRequest(for: job, application: credentials.translation))
        try TranslationHTTP.validate(status)
        let response = try JSONDecoder().decode(TranslationResponse.self, from: data)
        try validate(response.errorCode)
        guard let translation = response.translation, !translation.isEmpty else { throw OnlineTranslationError.emptyResult }
        return TranslationOutput(text: translation.joined(separator: "\n"))
    }

    static func translationRequest(for job: TranslationJob, application: Application) throws -> URLRequest {
        guard job.text.utf16.count <= 5000 else { throw OnlineTranslationError.textTooLong }
        return signedRequest(endpoint: endpoint, text: job.text,
                             fields: ["from": job.source.map(languageCode) ?? "auto", "to": languageCode(job.target)],
                             application: application)
    }

    static func signature(text: String, application: Application, salt: String, timestamp: String) -> String {
        let units = text.utf16
        let input = units.count <= 20 ? text :
            String(decoding: units.prefix(10), as: UTF16.self) + String(units.count) + String(decoding: units.suffix(10), as: UTF16.self)
        let data = Data((application.id + input + salt + timestamp + application.secret).utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func signedRequest(endpoint: URL, text: String, fields: [String: String],
                                      application: Application) -> URLRequest {
        let salt = UUID().uuidString
        let timestamp = String(Int(Date().timeIntervalSince1970))
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "appKey", value: application.id),
            URLQueryItem(name: "salt", value: salt),
            URLQueryItem(name: "curtime", value: timestamp),
            URLQueryItem(name: "signType", value: "v3"),
            URLQueryItem(name: "sign", value: signature(text: text, application: application, salt: salt, timestamp: timestamp)),
        ] + fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: endpoint, timeoutInterval: endpoint == dictionaryEndpoint ? 8 : 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery.map { Data($0.replacingOccurrences(of: "+", with: "%2B").utf8) }
        return request
    }

    static func dictionaryLookup(for job: TranslationJob) -> (text: String, source: String, dictionary: String)? {
        let text = job.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // shortcut: Try short unpunctuated text as a phrase, let the dictionary confirm a match.
        guard !text.isEmpty, text.count <= 48,
              text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?。！？；;，,").union(.newlines)) == nil,
              text.split(whereSeparator: \.isWhitespace).count <= 4 else { return nil }
        let source: String
        if let language = job.source {
            source = languageCode(language)
        } else {
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = [.english, .japanese, .korean, .simplifiedChinese, .traditionalChinese]
            recognizer.processString(text)
            guard let language = recognizer.dominantLanguage else { return nil }
            source = languageCode(.init(identifier: language.rawValue))
        }
        let target = languageCode(job.target)
        let pair = (source == "zh-CHT" ? "zh-CHS" : source, target == "zh-CHT" ? "zh-CHS" : target)
        let code: String
        switch pair {
        case ("en", "zh-CHS"): code = "ec"
        case ("zh-CHS", "en"): code = "ce"
        case ("en", "en"): code = "ee"
        case ("zh-CHS", "zh-CHS"): code = "yw"
        case ("ja", "zh-CHS"): code = "jc"
        case ("zh-CHS", "ja"): code = "cj"
        case ("ko", "zh-CHS"): code = "kc"
        case ("zh-CHS", "ko"): code = "ck"
        default: return nil
        }
        // The dictionary documents a single Chinese input code for both scripts.
        return (text, pair.0, code)
    }

    static func dictionaryResult(from data: Data, status: Int?, dictionary: String, word: String,
                                 source: String) throws -> TranslationDictionaryEntry? {
        try TranslationHTTP.validate(status)
        let response = try JSONDecoder().decode(DictionaryResponse.self, from: data)
        if response.errorCode == "120" { return nil }
        try validate(response.errorCode)
        let entries = response.result?.compactMap { $0[dictionary] } ?? []
        for entry in entries where entry.isWord != false {
            let wordNet = entry.wordNet ?? []
            let basic = entry.basic
            let definitions = ((basic?.explains?.flatMap(\.lines) ?? []) +
                               wordNet.flatMap { $0.meanings.map(\.meaning) } +
                               (entry.idiom.map { [$0.meaning] } ?? []))
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !definitions.isEmpty else { continue }
            let title = entry.returnPhrase?.first ?? word
            let voice = TranslationDictionaryEntry.voiceLanguage(source)
            var pronunciation: [TranslationDictionaryEntry.Pronunciation] = [
                (basic?.usPhonetic, "美", "en-US"), (basic?.ukPhonetic, "英", "en-GB"),
            ].compactMap { phonetic, label, language in
                guard let phonetic, !phonetic.isEmpty else { return nil }
                return .init(label: label, phonetic: phonetic, language: language)
            }
            if pronunciation.isEmpty, let phonetic = basic?.phonetic ?? basic?.phonetics?.first?.phonetic ?? wordNet.first?.phonetic,
               !phonetic.isEmpty {
                pronunciation = [.init(label: "发音", phonetic: phonetic, language: voice)]
            }
            let forms = (basic?.wordFormats ?? []).map { TranslationDictionaryEntry.Detail(label: $0.name, text: $0.value) }
            var seen = Set([title.lowercased()])
            let phrases = ((entry.phrases ?? []) + (entry.web ?? [])).compactMap { phrase -> TranslationDictionaryEntry.Detail? in
                guard !phrase.meanings.isEmpty, seen.insert(phrase.phrase.lowercased()).inserted else { return nil }
                return .init(label: phrase.phrase, text: phrase.meanings.joined(separator: "；"))
            }
            return TranslationDictionaryEntry(word: title, language: voice, definitions: definitions, pronunciation: pronunciation,
                                              tags: basic?.examType ?? [], forms: forms, phrases: Array(phrases.prefix(6)),
                                              sourceURL: YoudaoWebTranslation.dictionaryURL(word: title, dictionary: dictionary))
        }
        return nil
    }

    static func languageCode(_ language: Locale.Language) -> String {
        let identifier = TranslationLanguages.identifier(language)
        switch identifier {
        case "zh-Hans": return "zh-CHS"
        case "zh-Hant": return "zh-CHT"
        default: break
        }
        switch language.languageCode?.identifier {
        case "sr": return language.script?.identifier == "Latn" ? "sr-Latn" : "sr-Cyrl"
        case "jv": return "jw"
        case "nb": return "no"
        case "fil": return "tl"
        case let code?: return code
        case nil: return identifier
        }
    }

    private static func validate(_ code: String) throws {
        switch code {
        case "0": return
        case "102": throw OnlineTranslationError.unsupportedLanguages
        case "103": throw OnlineTranslationError.textTooLong
        case "108", "110", "111", "202", "203", "205": throw OnlineTranslationError.authentication
        case "401": throw OnlineTranslationError.quota
        case "411", "412": throw OnlineTranslationError.rateLimited
        default: throw OnlineTranslationError.server
        }
    }
}
