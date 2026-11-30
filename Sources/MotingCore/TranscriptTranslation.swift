import Foundation

public enum TranslationLanguage: String, CaseIterable, Codable, Sendable {
    case english = "en", simplifiedChinese = "zh-Hans", japanese = "ja", korean = "ko"
    case french = "fr", german = "de", spanish = "es"

    public var title: String {
        switch self {
        case .english: L("英语")
        case .simplifiedChinese: L("简体中文")
        case .japanese: L("日语")
        case .korean: L("韩语")
        case .french: L("法语")
        case .german: L("德语")
        case .spanish: L("西班牙语")
        }
    }

    /// 提示词使用固定名称，不随界面语言变化。
    public var promptName: String {
        switch self {
        case .english: "English"
        case .simplifiedChinese: "Simplified Chinese"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .french: "French"
        case .german: "German"
        case .spanish: "Spanish"
        }
    }
}

/// 翻译时的原文快照。文字、版本或分段变化都会使旧译文失效；说话人的显示名可以独立修改。
public struct TranslationSource: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let versionID: UUID
    public let channel: AudioChannel
    public let speakerLabel: String?
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String

    public static func paragraphs(from segments: [TranscriptSegment]) -> [Self] {
        TranscriptTurns.group(segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).map { turn in
            let first = turn.segments[0]
            return Self(id: turn.id, versionID: first.versionID, channel: first.channel, speakerLabel: first.speakerLabel,
                        start: turn.start, end: turn.end, text: TurnText(turn).text)
        }
    }

    public func displayName(_ names: [String: String]) -> String {
        if let label = speakerLabel { return names[label] ?? SpeakerLabel.display(label) }
        return channel == .mic ? L("我") : L("对方")
    }
}

public struct TranslatedParagraph: Codable, Equatable, Sendable, Identifiable {
    public let source: TranslationSource
    public let text: String
    public var id: UUID { source.id }

    public init(source: TranslationSource, text: String) {
        self.source = source
        self.text = text
    }
}

public struct TranscriptTranslation: Codable, Equatable, Sendable {
    public let language: TranslationLanguage
    public let paragraphs: [TranslatedParagraph]

    public init(language: TranslationLanguage, paragraphs: [TranslatedParagraph]) {
        self.language = language
        self.paragraphs = paragraphs
    }

    public func isCurrent(segments: [TranscriptSegment]) -> Bool {
        paragraphs.map(\.source) == TranslationSource.paragraphs(from: segments)
    }
}

public enum TranslationExporter {
    public static func plainText(title: String, translation: TranscriptTranslation, names: [String: String]) -> String {
        ([title, L("目标语言：\(translation.language.title)")] + translation.paragraphs.map { paragraph in
            let source = paragraph.source
            return "\(source.displayName(names)) \(MarkdownExporter.clock(source.start))\n\(L("原文"))：\(source.text)\n\(L("译文"))：\(paragraph.text)"
        }).joined(separator: "\n\n")
    }

    public static func markdown(title: String, translation: TranscriptTranslation, names: [String: String]) -> String {
        var out = "# \(title)\n\n" + L("目标语言：\(translation.language.title)") + "\n\n"
        for paragraph in translation.paragraphs {
            let source = paragraph.source
            out += "## [\(MarkdownExporter.clock(source.start))] \(source.displayName(names))\n\n"
            out += "**\(L("原文"))**\n\n\(source.text)\n\n**\(L("译文"))**\n\n\(paragraph.text)\n\n"
        }
        return out
    }
}
