import SwiftUI

struct TranslationDictionaryView: View {
    let entry: TranslationDictionaryEntry
    let pronounce: (String, String) -> Void
    let lookUp: (String) -> Void
    var plain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(entry.word).font(.title2.bold()).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                if entry.pronunciation.isEmpty { speaker(label: "播放词条发音", language: entry.language) }
                Spacer(minLength: 0)
                if let url = entry.sourceURL {
                    Link(destination: url) {
                        Label("有道词典", systemImage: "arrow.up.right").font(.caption)
                    }.help("打开有道词条")
                }
            }
            if let summary = entry.summary {
                Text(summary).font(.headline).textSelection(.enabled)
            }
            if !entry.pronunciation.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { pronunciations }
                    VStack(alignment: .leading, spacing: 6) { pronunciations }
                }
            }
            if !entry.tags.isEmpty {
                Text(entry.tags.joined(separator: " · "))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(entry.definitions.indices, id: \.self) { index in
                    Text(entry.definitions[index]).font(.body).textSelection(.enabled)
                }
            }
            if !entry.forms.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(entry.forms.indices, id: \.self) { index in
                        let form = entry.forms[index]
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(form.label).foregroundStyle(.secondary)
                            Text(form.text).textSelection(.enabled)
                        }
                    }
                }.font(.callout)
            }
            if !entry.phrases.isEmpty {
                Divider()
                Text("相关短语").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entry.phrases.indices, id: \.self) { index in
                        let phrase = entry.phrases[index]
                        VStack(alignment: .leading, spacing: 2) {
                            Button(phrase.label) { lookUp(phrase.label) }
                                .buttonStyle(.link).accessibilityLabel("查询 \(phrase.label)")
                            Text(phrase.text).textSelection(.enabled)
                        }
                    }
                }.font(.callout)
            }
        }
        .padding(plain ? 0 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !plain {
                Color(nsColor: .controlBackgroundColor)
            }
        }
        .overlay {
            if !plain {
                RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary).allowsHitTesting(false)
            }
        }
    }

    private var pronunciations: some View {
        ForEach(entry.pronunciation.indices, id: \.self) { index in
            let sound = entry.pronunciation[index]
            HStack(spacing: 5) {
                Text(sound.label).foregroundStyle(.secondary)
                Text(sound.phonetic).textSelection(.enabled)
                speaker(label: "播放\(sound.label)发音", language: sound.language)
            }.font(.callout).fixedSize(horizontal: true, vertical: false)
        }
    }

    private func speaker(label: String, language: String) -> some View {
        Button {
            pronounce(entry.word, language)
        } label: {
            Label(label, systemImage: "speaker.wave.2")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help("\(label)（系统语音）").modifier(PanelHover())
    }
}
