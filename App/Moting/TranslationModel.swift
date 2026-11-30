import Foundation
import MotingCore
import MotingStorage
import MotingSummary

struct TranslationKey: Hashable, Sendable {
    let meetingID: UUID
    let language: TranslationLanguage
}

/// 翻译仅由用户主动发起。保存原文快照，取消或失败不覆盖已有结果。
@MainActor
final class TranslationModel: ObservableObject {
    @Published private(set) var progress: [TranslationKey: Double] = [:]
    @Published private(set) var activeServices: [TranslationKey: SummaryService] = [:]
    @Published private(set) var errors: [TranslationKey: String] = [:]
    @Published private(set) var revision = 0
    private var tasks: [TranslationKey: Task<Void, Never>] = [:]
    private let env: AppEnvironment?
    private let settings: SummaryModel

    init(env: AppEnvironment?, settings: SummaryModel) {
        self.env = env
        self.settings = settings
    }

    func isGenerating(meetingID: UUID) -> Bool {
        progress.keys.contains { $0.meetingID == meetingID }
    }

    func stored(_ key: TranslationKey) throws -> StoredTranslation? {
        try env?.translations.load(meetingID: key.meetingID, language: key.language)
    }

    func generate(_ key: TranslationKey, segments: [TranscriptSegment]) {
        guard let env, !isGenerating(meetingID: key.meetingID) else { return }
        let service = settings.service
        errors[key] = nil
        let client: OpenAICompatibleClient
        do { client = try settings.client() } catch {
            errors[key] = error.localizedDescription
            return
        }
        progress[key] = 0
        activeServices[key] = service
        tasks[key] = Task {
            defer {
                progress[key] = nil
                activeServices[key] = nil
                tasks[key] = nil
            }
            do {
                let result = try await TranscriptTranslator(chat: client, contextChars: service.contextChars)
                    .translate(segments: segments, language: key.language) { [weak self] done, total in
                        await MainActor.run { self?.progress[key] = Double(done) / Double(max(1, total)) }
                    }
                try Task.checkCancellation()
                try env.translations.save(meetingID: key.meetingID, translation: result,
                                          provider: service.name, model: service.model, at: Date())
                revision += 1
            } catch {
                if !Task.isCancelled { errors[key] = error.localizedDescription }
            }
        }
    }

    func cancel(_ key: TranslationKey) { tasks[key]?.cancel() }

    func cancel(meetingID: UUID) {
        for (key, task) in tasks where key.meetingID == meetingID { task.cancel() }
        for key in errors.keys.filter({ $0.meetingID == meetingID }) { errors[key] = nil }
    }
}
