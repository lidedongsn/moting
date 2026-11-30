import Foundation
import GRDB
import Testing
import MotingCore
@testable import MotingStorage

private func translationFixture(_ db: AppDatabase) throws -> (UUID, [TranscriptSegment]) {
    let meeting = Meeting(id: UUID(), title: "合成会议", startedAt: Date(), endedAt: Date(), status: .done)
    try MeetingRepository(db: db).insert(meeting, tracks: [])
    let repo = TranscriptRepository(db: db)
    let version = try repo.createVersion(meetingID: meeting.id, kind: .final, engine: "test", model: "test", createdAt: Date())
    let segment = TranscriptSegment(versionID: version, channel: .mic, start: 2, end: 4, text: "你好。")
    try repo.append(segment)
    try repo.markCompleted(version, at: Date())
    return (meeting.id, [segment])
}

@Test func translationsPersistPerLanguageAndCascadeWithMeeting() throws {
    let db = try AppDatabase.inMemory()
    let (id, segments) = try translationFixture(db)
    let repo = TranslationRepository(db: db)
    let paragraphs = TranslationSource.paragraphs(from: segments).map { TranslatedParagraph(source: $0, text: "Hello.") }
    let english = TranscriptTranslation(language: .english, paragraphs: paragraphs)
    let japanese = TranscriptTranslation(language: .japanese, paragraphs: paragraphs)
    let date = Date(timeIntervalSince1970: 1_000)
    try repo.save(meetingID: id, translation: english, provider: "test", model: "test-model", at: date)
    try repo.save(meetingID: id, translation: japanese, provider: "test", model: "test-model", at: date)
    #expect(try repo.load(meetingID: id, language: .english)?.translation == english)
    #expect(try repo.load(meetingID: id, language: .japanese)?.translation == japanese)
    #expect(try repo.load(meetingID: id, language: .english)?.createdAt == date)
    #expect(try TranscriptRepository(db: db).segments(versionID: segments[0].versionID) == segments)
    let replacement = TranscriptTranslation(language: .english, paragraphs: paragraphs.map { TranslatedParagraph(source: $0.source, text: "Hi.") })
    try repo.save(meetingID: id, translation: replacement, provider: "other", model: "other", at: date)
    #expect(try repo.load(meetingID: id, language: .english)?.translation == replacement)
    #expect(try repo.load(meetingID: id, language: .japanese)?.translation == japanese)
    try MeetingRepository(db: db).delete(id)
    #expect(try repo.load(meetingID: id, language: .english) == nil)
    #expect(try repo.load(meetingID: id, language: .japanese) == nil)
    #expect(throws: (any Error).self) {
        try repo.save(meetingID: id, translation: english, provider: "test", model: "test", at: date)
    }
}

@Test func translationMigrationKeepsExistingMeetingsTranscriptsAndNotes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("moting-v7-\(UUID())")
    let url = root.appendingPathComponent("test.sqlite")
    defer { try? FileManager.default.removeItem(at: root) }
    let id: UUID
    let version: UUID
    do {
        let db = try AppDatabase.open(at: url)
        let fixture = try translationFixture(db)
        id = fixture.0
        version = fixture.1[0].versionID
        try TranscriptRepository(db: db).setText(segmentID: fixture.1[0].id, text: "编辑后的原文")
        try SummaryRepository(db: db).save(meetingID: id, summary: MeetingSummary(overview: "原纪要"), provider: "test", model: "test", at: Date())
        // 回到已发布的 v6 schema，模拟旧用户升级。
        try db.writer.write { db in
            try db.execute(sql: "DROP TABLE translation")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v7'")
        }
    }
    let reopened = try AppDatabase.open(at: url)
    #expect(try MeetingRepository(db: reopened).meeting(id) != nil)
    #expect(try TranscriptRepository(db: reopened).segments(versionID: version).first?.text == "编辑后的原文")
    #expect(try SummaryRepository(db: reopened).load(meetingID: id)?.summary?.overview == "原纪要")
    #expect(try TranslationRepository(db: reopened).load(meetingID: id, language: .english) == nil)
}
