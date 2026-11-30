import Foundation
import Testing
@testable import MotingCore

private func translationSegments() -> [TranscriptSegment] {
    let version = UUID()
    return [TranscriptSegment(versionID: version, channel: .mic, start: 1, end: 3, text: "Hello."),
            TranscriptSegment(versionID: version, channel: .mic, start: 4, end: 6, text: "Welcome."),
            TranscriptSegment(versionID: version, channel: .system, speakerLabel: "说话人 1", start: 7, end: 9, text: "谢谢。")]
}

@Test func translationSnapshotsKeepTurnsAndDetectSourceChanges() throws {
    let segments = translationSegments()
    let sources = TranslationSource.paragraphs(from: segments)
    #expect(sources.count == 2)
    #expect(sources[0].text == "Hello. Welcome.")
    let translation = TranscriptTranslation(language: .simplifiedChinese,
        paragraphs: sources.map { TranslatedParagraph(source: $0, text: "译文") })
    #expect(translation.isCurrent(segments: segments))
    #expect(translation.isCurrent(segments: Array(segments.reversed())), "输入顺序不影响按时间排序的快照")
    var edited = segments
    edited[0].text = "Changed."
    #expect(!translation.isCurrent(segments: edited))
    #expect(!translation.isCurrent(segments: Array(segments.dropLast())))
    edited = segments
    edited[0].versionID = UUID()
    #expect(!translation.isCurrent(segments: edited))
    let data = try JSONEncoder().encode(translation)
    #expect(try JSONDecoder().decode(TranscriptTranslation.self, from: data) == translation)
}

@Test func bilingualExportKeepsOriginalTimesAndRenamedSpeakers() {
    let sources = TranslationSource.paragraphs(from: translationSegments())
    let translation = TranscriptTranslation(language: .english, paragraphs: [
        TranslatedParagraph(source: sources[0], text: "Hello. Welcome."),
        TranslatedParagraph(source: sources[1], text: "Thank you.")])
    let names = ["说话人 1": "Alex"]
    let markdown = TranslationExporter.markdown(title: "会议", translation: translation, names: names)
    #expect(markdown.contains("[00:00:07] Alex"))
    #expect(markdown.contains("谢谢。"))
    #expect(markdown.contains("Thank you."))
    let plain = TranslationExporter.plainText(title: "会议", translation: translation, names: names)
    #expect(plain.contains("Alex 00:00:07"))
    #expect(!plain.contains("**"))
    #expect(sources[1].displayName(["说话人 1": "Sam"]) == "Sam")
}
