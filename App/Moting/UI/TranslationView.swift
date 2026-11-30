import AppKit
import MotingCore
import MotingStorage
import SwiftUI
import UniformTypeIdentifiers

struct TranslationView: View {
    let meeting: Meeting
    let segments: [TranscriptSegment]
    let names: [String: String]
    @ObservedObject var model: TranslationModel
    @ObservedObject var settings: SummaryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @AppStorage("translation.targetLanguage") private var languageCode = TranslationLanguage.english.rawValue
    @State private var stored: StoredTranslation?
    @State private var loadError: String?
    @State private var exportError: String?

    private var language: TranslationLanguage { TranslationLanguage(rawValue: languageCode) ?? .english }
    private var key: TranslationKey { TranslationKey(meetingID: meeting.id, language: language) }
    private var busy: Bool { model.isGenerating(meetingID: meeting.id) }
    private var displayed: StoredTranslation? { stored.flatMap { $0.translation.language == language ? $0 : nil } }
    private var current: Bool { displayed?.translation.isCurrent(segments: segments) == true }
    private var ready: Bool {
        settings.isReady && settings.service.validationError == nil
            && !settings.service.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var privacyNotice: String {
        let service = model.activeServices[key] ?? settings.service
        return service.isLocal
            ? L("使用本机的 \(service.model) 翻译，转写文字留在这台 Mac 上。")
            : L("翻译时会将当前转写文字发送给 \(service.name)，不包含录音。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let error = model.errors[key] ?? loadError ?? exportError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    .padding(.horizontal, 24).padding(.top, 12)
            }
            if let stored = displayed {
                if !current {
                    Label("原文已修改或重新转写，请重新翻译。下面保留上次翻译时的原文与译文。", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout).foregroundStyle(.orange).padding(.horizontal, 24).padding(.top, 12)
                }
                comparison(stored.translation)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "character.bubble").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text(busy ? L("正在翻译转写稿…") : L("按段查看原文和译文"))
                        .font(.title3.weight(.semibold))
                    Text("保留说话人与时间戳，翻译结果单独保存，不会修改原文。")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
            Divider()
            footer
        }
        .frame(minWidth: 800, idealWidth: 920, minHeight: 560, idealHeight: 680)
        .background(Theme.canvas)
        .onAppear {
            if let active = model.progress.keys.first(where: { $0.meetingID == meeting.id }) {
                languageCode = active.language.rawValue
            } else if TranslationLanguage(rawValue: languageCode) == nil {
                languageCode = TranslationLanguage.english.rawValue
            }
        }
        .task(id: "\(meeting.id)-\(language.rawValue)-\(model.revision)") {
            stored = nil
            loadError = nil
            exportError = nil
            do { stored = try model.stored(key) } catch { loadError = error.localizedDescription }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("翻译转写稿").font(.title2.weight(.semibold))
                    Text(meeting.title).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Picker("目标语言", selection: $languageCode) {
                    ForEach(TranslationLanguage.allCases, id: \.rawValue) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                .frame(width: 190).disabled(busy)
            }
            Text(privacyNotice)
                .font(.callout).foregroundStyle(.secondary)
            if !ready && !busy {
                Button("配置 AI 服务") {
                    UserDefaults.standard.set("summary", forKey: SettingsRoot.paneKey)
                    openSettings()
                }
            }
            if let progress = model.progress[key] {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                    Text("\(Int(progress * 100))%").monospacedDigit().frame(width: 40)
                    Button("取消翻译") { model.cancel(key) }
                }
            }
        }
        .padding(24)
    }

    private func comparison(_ translation: TranscriptTranslation) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(translation.paragraphs) { paragraph in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(MarkdownExporter.clock(paragraph.source.start))  \(paragraph.source.displayName(names))")
                                .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                            HStack(alignment: .top, spacing: 24) {
                                column(L("原文"), paragraph.source.text)
                                column(language.title, paragraph.text)
                            }
                        }
                        Divider()
                    }
                }
                .padding(24)
            }
            .task(id: translation) {
                if let first = translation.paragraphs.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func column(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("拷贝双语文本") {
                guard let stored = displayed, current else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(TranslationExporter.plainText(title: meeting.title,
                    translation: stored.translation, names: names), forType: .string)
            }
            .disabled(!current)
            Button("导出双语 Markdown", action: export).disabled(!current)
            Spacer()
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(displayed == nil ? L("开始翻译") : L("重新翻译")) { model.generate(key, segments: segments) }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .disabled(busy || !ready || segments.isEmpty || meeting.status == .recording)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private func export() {
        guard let stored = displayed, current else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(meeting.title.replacingOccurrences(of: "/", with: "-"))-\(language.rawValue).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TranslationExporter.markdown(title: meeting.title, translation: stored.translation, names: names)
                .write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch { exportError = L("导出失败：\(error.localizedDescription)") }
    }
}
