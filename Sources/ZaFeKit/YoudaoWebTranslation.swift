import Foundation
import NaturalLanguage

enum YoudaoWebTranslation {
    static func translate(_ job: TranslationJob,
                          send: @Sendable (URLRequest) async throws -> (Data, Int?) = TranslationHTTP.send,
                          translatePage: @Sendable (TranslationWebPage) async throws -> String = {
                              try await TranslationWebReader.translate($0)
                          }) async throws -> TranslationOutput {
        if let lookup = YoudaoTranslation.dictionaryLookup(for: job),
           let lookupURL = dictionaryURL(word: lookup.text, dictionary: lookup.dictionary) {
            do {
                let (data, status) = try await send(URLRequest(url: lookupURL, timeoutInterval: 5))
                try TranslationHTTP.validate(status)
                if let entry = try dictionaryEntry(from: data, word: lookup.text, source: lookup.source, url: lookupURL) {
                    return TranslationOutput(dictionary: entry)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        return TranslationOutput(text: try await translatePage(webPage(for: job)))
    }

    static func webPage(for job: TranslationJob) -> TranslationWebPage {
        let detected = NLLanguageRecognizer.dominantLanguage(for: job.text).map { Locale.Language(identifier: $0.rawValue) }
        let fallback = job.target.languageCode?.identifier == "en" ? "zh-Hans" : "en"
        let source = YoudaoTranslation.languageCode(job.source ?? detected ?? .init(identifier: fallback))
        let target = YoudaoTranslation.languageCode(job.target)
        return TranslationWebPage(url: URL(string: "https://fanyi.youdao.com/#/TextTranslate")!,
                                  input: .init(text: job.text, source: source, target: target))
    }

    static func dictionaryURL(word: String, dictionary: String) -> URL? {
        guard let encodedWord = TranslationWebPage.encodeComponent(word) else { return nil }
        let language: String
        switch dictionary {
        case "ec", "ce": language = "eng"
        case "jc", "cj": language = "jap"
        case "kc", "ck": language = "ko"
        default: return nil
        }
        return URL(string: "https://dict.youdao.com/w/\(language)/\(encodedWord)/")
    }

    static func dictionaryEntry(from data: Data, word: String, source: String, url: URL) throws -> TranslationDictionaryEntry? {
        let html = String(decoding: data, as: UTF8.self)
        let document = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let root = "//*[@id='phrsListTab']"
        let definitions = try texts(in: document, at: "\(root)/*[\(hasClass("trans-container"))]/ul/li")
        guard !definitions.isEmpty else { return nil }
        let title = try texts(in: document, at: "\(root)//span[\(hasClass("keyword"))]").first ?? word
        let voice = TranslationDictionaryEntry.voiceLanguage(source)
        let pronunciation = try document.nodes(forXPath: "\(root)//span[\(hasClass("pronounce"))]").compactMap { node -> TranslationDictionaryEntry.Pronunciation? in
            guard let phonetic = try texts(in: node, at: "./span[\(hasClass("phonetic"))]").first else { return nil }
            let label = try texts(in: node, at: "./text()").first
            switch label {
            case "英": return .init(label: "英", phonetic: phonetic, language: "en-GB")
            case "美": return .init(label: "美", phonetic: phonetic, language: "en-US")
            default: return .init(label: "发音", phonetic: phonetic, language: voice)
            }
        }
        let phonetic = try texts(in: document, at: "\(root)//span[\(hasClass("phonetic"))]").first
        let forms = try texts(in: document, at: "\(root)/*[\(hasClass("trans-container"))]/p[\(hasClass("additional"))]")
            .flatMap(wordForms)
        let tags = try texts(in: document, at: "//*[@id='collinsResult']//span[\(hasClass("rank"))]")
            .flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        let rows = try document.nodes(forXPath: "(//*[@id='webPhrase' or @id='wordGroup']//p[\(hasClass("wordGroup"))])[position() <= 12]")
        var seen = Set<String>()
        let phrases = try rows.compactMap { row -> TranslationDictionaryEntry.Detail? in
            guard let label = try texts(in: row, at: "./span[\(hasClass("contentTitle"))]").first else { return nil }
            let translation = try texts(in: row, at: "./text()").joined(separator: " ")
                .replacingOccurrences(of: #"\s*[;；]\s*"#, with: "；", options: .regularExpression)
            guard !translation.isEmpty, seen.insert(label.lowercased()).inserted else { return nil }
            return .init(label: label, text: translation)
        }
        let sounds = pronunciation.isEmpty ? phonetic.map { [TranslationDictionaryEntry.Pronunciation(label: "发音", phonetic: $0, language: voice)] } ?? [] :
            pronunciation
        return TranslationDictionaryEntry(word: title, language: voice, definitions: definitions, pronunciation: sounds,
                                          tags: tags, forms: forms, phrases: Array(phrases.prefix(6)), sourceURL: url)
    }

    private static func hasClass(_ name: String) -> String {
        "contains(concat(' ', normalize-space(@class), ' '), ' \(name) ')"
    }

    private static func texts(in node: XMLNode, at path: String) throws -> [String] {
        try node.nodes(forXPath: path).compactMap(\.stringValue).map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty }
    }

    private static func wordForms(in text: String) -> [TranslationDictionaryEntry.Detail] {
        let names = /复数|过去式|过去分词|现在分词|第三人称单数|比较级|最高级/
        let matches = text.matches(of: names)
        return matches.enumerated().compactMap { index, match in
            let end = index + 1 < matches.count ? matches[index + 1].range.lowerBound : text.endIndex
            let value = text[match.range.upperBound..<end].trimmingCharacters(in: CharacterSet(charactersIn: " []:：;；"))
            return value.isEmpty ? nil : .init(label: String(match.output), text: value)
        }
    }
}
