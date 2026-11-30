import Foundation
import GRDB
import MotingCore

public struct StoredTranslation: Sendable, Equatable {
    public let translation: TranscriptTranslation
    public let provider: String
    public let model: String
    public let createdAt: Date
}

/// 每场会议每种目标语言保留一份完整译文。失败不写入，会议删除时级联清理。
public final class TranslationRepository: Sendable {
    private let db: AppDatabase

    public init(db: AppDatabase) { self.db = db }

    public func save(meetingID: UUID, translation: TranscriptTranslation, provider: String, model: String, at: Date) throws {
        let json = String(decoding: try JSONEncoder().encode(translation), as: UTF8.self)
        try db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO translation (meetingId, language, json, provider, model, createdAt) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(meetingId, language) DO UPDATE SET json = excluded.json, provider = excluded.provider,
                    model = excluded.model, createdAt = excluded.createdAt
                """, arguments: [meetingID.uuidString, translation.language.rawValue, json, provider, model, at])
        }
    }

    public func load(meetingID: UUID, language: TranslationLanguage) throws -> StoredTranslation? {
        try db.writer.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM translation WHERE meetingId = ? AND language = ?",
                                            arguments: [meetingID.uuidString, language.rawValue]) else { return nil }
            let json: String = row["json"]
            return StoredTranslation(translation: try JSONDecoder().decode(TranscriptTranslation.self, from: Data(json.utf8)),
                                     provider: row["provider"], model: row["model"], createdAt: row["createdAt"])
        }
    }
}
