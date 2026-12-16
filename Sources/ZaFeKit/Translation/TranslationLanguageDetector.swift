import Foundation
import NaturalLanguage

/// Detects the language of translation input locally so the target language can follow it.
enum TranslationLanguageDetector {
    static func detect(_ text: String, preferred: [Locale.Language] = []) -> Locale.Language? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let scripts = Scripts(trimmed)
        if let scripted = scripts.language { return scripted }

        let recognizer = NLLanguageRecognizer()
        if scripts.isHanOnly {
            recognizer.languageConstraints = [.simplifiedChinese, .traditionalChinese]
        }
        var hints: [NLLanguage: Double] = [:]
        for (index, language) in preferred.prefix(3).enumerated() {
            hints[NLLanguage(rawValue: TranslationLanguages.identifier(language))] = index == 0 ? 2 : 1.5
        }
        // English and Chinese detection is reliable enough to keep as a baseline hint.
        hints[.english] = max(hints[.english] ?? 0, 1)
        hints[.simplifiedChinese] = max(hints[.simplifiedChinese] ?? 0, 1)
        recognizer.languageHints = hints
        recognizer.processString(trimmed)

        guard let dominant = recognizer.dominantLanguage else {
            if scripts.han > 0 { return Locale.Language(identifier: "zh-Hans") }
            if scripts.latin > 0 { return Locale.Language(identifier: "en") }
            return preferred.first
        }
        let confidence = recognizer.languageHypotheses(withMaximum: 3)[dominant] ?? 0
        if trimmed.count <= 2, confidence < 0.5 {
            if scripts.han > 0 { return Locale.Language(identifier: "zh-Hans") }
            if scripts.latin > 0 { return Locale.Language(identifier: "en") }
            return preferred.first ?? Locale.Language(identifier: dominant.rawValue)
        }
        return Locale.Language(identifier: dominant.rawValue)
    }
}

private struct Scripts {
    var han = 0
    var kana = 0
    var hangul = 0
    var latin = 0

    init(_ text: String) {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040 ... 0x30FF, 0x31F0 ... 0x31FF:
                kana += 1
            case 0xAC00 ... 0xD7AF, 0x1100 ... 0x11FF, 0x3130 ... 0x318F:
                hangul += 1
            case 0x4E00 ... 0x9FFF, 0x3400 ... 0x4DBF, 0xF900 ... 0xFAFF:
                han += 1
            case 0x41 ... 0x5A, 0x61 ... 0x7A:
                latin += 1
            default:
                break
            }
        }
    }

    var isHanOnly: Bool { han > 0 && kana == 0 && hangul == 0 && latin == 0 }

    var language: Locale.Language? {
        if kana > 0 { return Locale.Language(identifier: "ja") }
        if hangul > 0, han == 0 { return Locale.Language(identifier: "ko") }
        return nil
    }
}
