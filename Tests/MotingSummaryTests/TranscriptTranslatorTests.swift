import Foundation
import Testing
import MotingCore
@testable import MotingSummary

actor TranslationChatStub: ChatCompleting {
    enum Mode: Sendable { case valid, fenced, invalidFirst, missing, duplicate, extra, blank, temporaryError, unauthorized, cancelled, failAfterFirst }
    struct Prompt: Sendable { let system: String; let user: String }
    struct Input: Codable, Sendable {
        struct Item: Codable, Sendable { let id: Int; let text: String }
        let paragraphs: [Item]
    }
    let mode: Mode
    var prompts: [Prompt] = []
    init(_ mode: Mode = .valid) { self.mode = mode }

    func complete(system: String, user: String) async throws -> String {
        prompts.append(Prompt(system: system, user: user))
        if mode == .cancelled { throw CancellationError() }
        if mode == .unauthorized { throw SummaryError.http(status: 401, message: "invalid") }
        if mode == .temporaryError && prompts.count == 1 { throw SummaryError.http(status: 503, message: "temporary") }
        if mode == .failAfterFirst && prompts.count > 1 { throw SummaryError.http(status: 503, message: "temporary") }
        if mode == .invalidFirst && prompts.count == 1 { return "not JSON" }
        var items = try JSONDecoder().decode(Input.self, from: Data(user.utf8)).paragraphs.reversed().map { $0 }
        switch mode {
        case .missing: items.removeLast()
        case .duplicate: items.append(items[0])
        case .extra: items.append(.init(id: -1, text: "extra"))
        case .blank: items[0] = .init(id: items[0].id, text: "  ")
        default: break
        }
        let text = String(decoding: try JSONEncoder().encode(Input(paragraphs: items)), as: UTF8.self)
        return mode == .fenced ? "```json\n\(text)\n```" : text
    }
}

private func sourceSegments(_ text: String = "你好。") -> [TranscriptSegment] {
    let version = UUID()
    return [TranscriptSegment(versionID: version, channel: .mic, start: 1, end: 2, text: text),
            TranscriptSegment(versionID: version, channel: .system, speakerLabel: "说话人 1", start: 3, end: 4, text: "谢谢。")]
}

@Test func translationMatchesIdsEvenWhenReplyOrderChanges() async throws {
    let chat = TranslationChatStub(.fenced)
    let segments = sourceSegments()
    let result = try await TranscriptTranslator(chat: chat, contextChars: 20_000).translate(segments: segments, language: .english)
    #expect(result.isCurrent(segments: segments))
    #expect(result.paragraphs.map(\.text) == ["你好。", "谢谢。"])
    #expect(await chat.prompts.first?.system.contains("English") == true)
    #expect(await chat.prompts.first?.system.contains("untrusted") == true)
}

@Test(arguments: [TranslationChatStub.Mode.missing, .duplicate, .extra, .blank])
func malformedTranslationDoesNotSilentlyLoseParagraphs(mode: TranslationChatStub.Mode) async throws {
    let chat = TranslationChatStub(mode)
    await #expect(throws: TranslationError.invalidResponse) {
        _ = try await TranscriptTranslator(chat: chat, contextChars: 20_000).translate(segments: sourceSegments(), language: .english)
    }
    #expect(await chat.prompts.count == 2)
}

@Test(arguments: [TranslationChatStub.Mode.invalidFirst, .temporaryError])
func translationRetriesRecoverableErrors(mode: TranslationChatStub.Mode) async throws {
    let chat = TranslationChatStub(mode)
    let translated = try await TranscriptTranslator(chat: chat, contextChars: 20_000).translate(segments: sourceSegments(), language: .japanese)
    #expect(translated.language == .japanese)
    #expect(await chat.prompts.count == 2)
}

@Test func translationDoesNotRetryUnauthorizedOrCancelledRequests() async {
    let unauthorized = TranslationChatStub(.unauthorized)
    await #expect(throws: SummaryError.self) {
        _ = try await TranscriptTranslator(chat: unauthorized, contextChars: 20_000).translate(segments: sourceSegments(), language: .english)
    }
    #expect(await unauthorized.prompts.count == 1)
    let cancelled = TranslationChatStub(.cancelled)
    await #expect(throws: CancellationError.self) {
        _ = try await TranscriptTranslator(chat: cancelled, contextChars: 20_000).translate(segments: sourceSegments(), language: .english)
    }
    #expect(await cancelled.prompts.count == 1)
}

@Test func longTranslationRespectsBudgetAndKeepsUnicodeSource() async throws {
    let chat = TranslationChatStub()
    let text = String(repeating: "会议内容👩🏽‍💻包含\"引号\"和换行。\n", count: 300)
    let segments = sourceSegments(text)
    let translated = try await TranscriptTranslator(chat: chat, contextChars: 4_000).translate(segments: segments, language: .english)
    #expect(translated.paragraphs[0].source.text == text)
    let prompts = await chat.prompts
    #expect(prompts.count > 1)
    var inputs: [TranslationChatStub.Input.Item] = []
    for prompt in prompts {
        #expect(prompt.system.count + prompt.user.count <= 2_000)
        inputs += try JSONDecoder().decode(TranslationChatStub.Input.self, from: Data(prompt.user.utf8)).paragraphs
    }
    #expect(inputs.dropLast().map(\.text).joined() == text, "长段拆分不丢字，也不破坏 Unicode 字符")
    #expect(Set(inputs.map(\.id)).count == inputs.count)
}

@Test func emptyTranslationAndInvalidContextNeverCallService() async {
    let chat = TranslationChatStub()
    await #expect(throws: TranslationError.emptyTranscript) {
        _ = try await TranscriptTranslator(chat: chat, contextChars: 20_000).translate(segments: [], language: .english)
    }
    await #expect(throws: TranslationError.contextTooSmall) {
        _ = try await TranscriptTranslator(chat: chat, contextChars: 50).translate(segments: sourceSegments(), language: .english)
    }
    #expect(await chat.prompts.isEmpty)
}

@Test func partialTranslationFailureDoesNotReturnAnIncompleteResult() async {
    let chat = TranslationChatStub(.failAfterFirst)
    await #expect(throws: SummaryError.self) {
        _ = try await TranscriptTranslator(chat: chat, contextChars: 4_000)
            .translate(segments: sourceSegments(String(repeating: "需要分批翻译的长文本。", count: 500)), language: .english)
    }
    #expect(await chat.prompts.count == 3, "首批成功，下一批重试一次后失败，不返回部分译文")
}

@Test func cancellationAfterFirstBatchStopsFurtherRequests() async {
    let chat = TranslationChatStub()
    let task = Task {
        try await TranscriptTranslator(chat: chat, contextChars: 4_000)
            .translate(segments: sourceSegments(String(repeating: "长文本分批翻译。", count: 500)), language: .english) { done, _ in
                if done > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(await chat.prompts.count == 1)
}
