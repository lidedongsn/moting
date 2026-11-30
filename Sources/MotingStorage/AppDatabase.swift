import Foundation
import GRDB

public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    private init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        // 删除时把内容清零，不留在文件的空闲页里：删掉的会议就是真的没了
        config.prepareDatabase { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
        let database = try AppDatabase(writer: DatabasePool(path: url.path, configuration: config))
        try database.clearFreePages()
        return database
    }

    /// 老版本删过的内容可能还留在空闲页里；有空闲页就整理一次，文件也会变小
    private func clearFreePages() throws {
        try writer.barrierWriteWithoutTransaction { db in
            guard try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0 > 0 else { return }
            try db.execute(sql: "VACUUM")
            try db.checkpoint(.truncate)
        }
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue())
    }

    /// 只追加新迁移，不修改已发布的迁移
    private static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "meeting") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("startedAt", .datetime).notNull().indexed()
                t.column("endedAt", .datetime)
                t.column("status", .text).notNull().indexed()
            }
            try db.create(table: "audioTrack") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("channel", .text).notNull()
                t.column("relativePath", .text).notNull()
                t.column("sampleRate", .integer).notNull()
            }
            try db.create(table: "mark") { t in
                t.primaryKey("id", .text)
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("at", .double).notNull()
            }
            try db.create(table: "pause") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
            }
        }
        m.registerMigration("v2") { db in
            try db.create(table: "transcriptVersion") { t in
                t.primaryKey("id", .text)
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("engine", .text).notNull()
                t.column("model", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "segment") { t in
                t.primaryKey("id", .text)
                t.belongsTo("version", inTable: "transcriptVersion", onDelete: .cascade).notNull()
                t.column("channel", .text).notNull()
                t.column("speakerLabel", .text)
                t.column("start", .double).notNull()
                t.column("end", .double).notNull()
                t.column("text", .text).notNull()
            }
        }
        m.registerMigration("v3") { db in
            try db.create(table: "job") { t in
                t.primaryKey("id", .text)
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("status", .text).notNull().indexed()
                t.column("completedSteps", .text).notNull()
                t.column("progress", .double).notNull()
                t.column("error", .text)
                t.column("modelId", .text).notNull()
                t.column("versionId", .text)
                t.column("filterOutcome", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "speaker") { t in
                t.belongsTo("meeting", onDelete: .cascade).notNull()
                t.column("label", .text).notNull()
                t.column("displayName", .text).notNull()
                t.primaryKey(["meetingId", "label"])
            }
            try db.alter(table: "transcriptVersion") { t in
                t.add(column: "completedAt", .datetime)
            }
        }
        m.registerMigration("v4") { db in
            // AI 纪要：每场会议一份，重新生成时覆盖；解析失败时保存模型原文
            try db.create(table: "summary") { t in
                t.primaryKey("meetingId", .text).references("meeting", onDelete: .cascade)
                t.column("json", .text)
                t.column("raw", .text)
                t.column("error", .text)
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }
        m.registerMigration("v5") { db in
            // 连续意外中断的次数，防止任务反复把 app 带崩
            try db.alter(table: "job") { t in t.add(column: "interruptions", .integer).notNull().defaults(to: 0) }
        }
        m.registerMigration("v6") { db in
            // 手动编辑转写稿时保留识别的原文，可以恢复
            try db.alter(table: "segment") { t in t.add(column: "originalText", .text) }
        }
        m.registerMigration("v7") { db in
            try db.create(table: "translation") { t in
                t.column("meetingId", .text).notNull().references("meeting", onDelete: .cascade)
                t.column("language", .text).notNull()
                t.column("json", .text).notNull()
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.primaryKey(["meetingId", "language"])
            }
        }
        return m
    }
}
