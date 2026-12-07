import SwiftUI
import UIKit

/// 课堂主界面。对应 Android 版 ClassroomScreen + SubtitleManager 的可见部分。
///
/// 布局：顶部状态条（时长/电平/知识库条数）→ 中部实时字幕（当前句大字 + 历史滚动）
/// → 底部控制条（开始/停止/断句/总结/导出）。
struct ClassroomView: View {

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var knowledge: KnowledgeStore
    @EnvironmentObject private var store: SessionStore

    @StateObject private var capture = AudioCaptureEngine()

    @State private var session: CourseSession?
    @State private var recentSegments: [TranscriptSegment] = []
    @State private var contextBuffer: [String] = []
    @State private var answers: [QAAnswer] = []
    @State private var isAnswering = false
    @State private var isSummarizing = false
    @State private var statusText = "准备就绪"
    @State private var errorText: String?
    @State private var showExport = false
    @State private var exportURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            subtitleArea
            controlBar
        }
        .navigationTitle(session?.title ?? "课堂回声")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .alert("出错了", isPresented: .constant(errorText != nil)) {
            Button("好") { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
        .sheet(isPresented: $showExport) {
            if let exportURL {
                ShareSheet(items: [exportURL])
            }
        }
        .onAppear {
            capture.onSegment = { segment in
                Task { @MainActor in await handle(segment: segment) }
            }
            capture.onPartRotated = { url in
                guard var current = session else { return }
                let name = url.lastPathComponent
                guard !current.audioFiles.contains(name) else { return }
                current.audioFiles.append(name)
                session = current
            }
            UIApplication.shared.isIdleTimerDisabled = true
            knowledge.apply(enabled: settings.enabledPacks)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: settings.enabledPacks) { _, newValue in
            knowledge.apply(enabled: newValue)
        }
    }

    // MARK: - 状态条

    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(capture.state == .running ? Color.red : Color.secondary)
                .frame(width: 10, height: 10)
            Text(durationLabel)
                .font(.system(.subheadline, design: .monospaced))
            LevelMeter(level: capture.audioLevel)
                .frame(width: 80, height: 6)
            Spacer()
            Text("知识库 \(knowledge.entries.count) 条")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private var durationLabel: String {
        let s = capture.recordedSeconds
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: - 字幕区

    private var subtitleArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(recentSegments) { segment in
                        HStack(alignment: .top, spacing: 8) {
                            Text(segment.timeLabel)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .frame(width: 44, alignment: .leading)
                            Text(segment.text)
                                .font(.body)
                        }
                        .id(segment.id)
                    }

                    if !capture.partialText.isEmpty {
                        Text(capture.partialText)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("partial")
                    }

                    ForEach(answers) { item in
                        AnswerCard(answer: item)
                    }

                    if isAnswering || isSummarizing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(statusText).font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding()
            }
            .onChange(of: recentSegments.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: capture.partialText) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    // MARK: - 控制条

    private var controlBar: some View {
        HStack(spacing: 12) {
            if capture.state == .running {
                Button {
                    capture.flushSegment()
                } label: {
                    Label("断句", systemImage: "scissors")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    Task { await stopSession() }
                } label: {
                    Label("停止", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    Task { await startSession() }
                } label: {
                    Label("开始上课", systemImage: "mic.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(session != nil && isSummarizing)
            }

            Menu {
                Button {
                    Task { await runSummary() }
                } label: {
                    Label("生成总结", systemImage: "doc.text")
                }
                .disabled(session == nil || isSummarizing || !settings.isLLMConfigured)

                Button {
                    Task { await runCloudRefine() }
                } label: {
                    Label("云端精修识别", systemImage: "cloud")
                }
                .disabled(session == nil || !settings.isCloudASRConfigured)

                Button {
                    exportMarkdown()
                } label: {
                    Label("导出 Markdown", systemImage: "square.and.arrow.up")
                }
                .disabled(session == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title2)
            }
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    // MARK: - 流程

    private func startSession() async {
        errorText = nil
        let granted = await AudioCaptureEngine.requestPermissions()
        guard granted else {
            errorText = "需要麦克风与语音识别权限，请在系统设置中开启"
            return
        }
        let created = store.create(title: "")
        session = created
        recentSegments = []
        contextBuffer = []
        answers = []
        statusText = "正在录音"
        await capture.start(sessionID: created.id,
                            localeIdentifier: settings.speechLocale,
                            onDevice: settings.useOnDeviceASR)
        if case let .failed(message) = capture.state {
            errorText = message
            capture.stop()
            // 启动失败：把这条空会话删掉，别在列表里留垃圾。
            store.delete(created)
            session = nil
            return
        }
        // part-00 不会触发 onPartRotated，这里手动登记首个分片。
        if let first = capture.currentPartName, !created.audioFiles.contains(first) {
            var updated = created
            updated.audioFiles.append(first)
            session = updated
        }
    }

    private func stopSession() async {
        // 停止前先把当前分片登记上，避免最后一片没进 audioFiles。
        if let last = capture.currentPartName,
           var current = session, !current.audioFiles.contains(last) {
            current.audioFiles.append(last)
            session = current
        }
        capture.stop()
        guard var session else { return }
        session.durationMs = capture.recordedSeconds * 1000
        session.segments = recentSegments
        session.answers = answers
        store.update(session)
        self.session = session
        statusText = "已保存 \(session.wordCount) 字"
    }

    private func handle(segment: TranscriptSegment) async {
        recentSegments.append(segment)
        if recentSegments.count > 300 {
            recentSegments.removeFirst(recentSegments.count - 300)
        }
        contextBuffer.append(segment.text)
        if contextBuffer.count > 8 { contextBuffer.removeFirst() }

        guard var session else { return }
        session.segments = recentSegments
        store.update(session)

        guard settings.qaEnabled, settings.isLLMConfigured, !isAnswering else { return }
        guard QAEngine.looksLikeQuestion(segment.text) else { return }

        isAnswering = true
        statusText = "检测到提问，正在作答"
        defer { isAnswering = false }

        let engine = QAEngine(
            client: settings.llmClient,
            knowledge: knowledge.search(segment.text),
            courseName: session.title,
            minConfidence: settings.qaMinConfidence
        )
        do {
            if let answer = try await engine.answer(utterance: segment.text,
                                                    context: Array(contextBuffer.dropLast())) {
                answers.append(answer)
                session.answers = answers
                store.update(session)
            }
        } catch {
            errorText = "作答失败：\(error.localizedDescription)"
        }
    }

    private func runSummary() async {
        guard var session else { return }
        isSummarizing = true
        statusText = "准备总结"
        defer { isSummarizing = false }

        let engine = SummaryEngine(client: settings.llmClient, courseName: session.title)
        do {
            let markdown = try await engine.summarize(transcript: session.transcriptText) { _, label in
                statusText = label
            }
            session.summaryMarkdown = markdown
            store.update(session)
            self.session = session
            statusText = markdown.isEmpty ? "内容太短，无需总结" : "总结完成"
        } catch {
            errorText = "总结失败：\(error.localizedDescription)"
        }
    }

    private func runCloudRefine() async {
        guard var session else { return }
        let files = session.audioFiles.compactMap { name -> URL? in
            let url = SessionStore.audioFolder(for: session.id).appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard !files.isEmpty else {
            errorText = "没有找到录音分片"
            return
        }
        isSummarizing = true
        statusText = "云端精修中"
        defer { isSummarizing = false }

        do {
            let result = try await settings.cloudTranscriber.transcribe(files: files) { progress in
                statusText = "云端精修 \(Int(progress * 100))%"
            }
            session.segments = result.segments
            recentSegments = result.segments
            store.update(session)
            self.session = session
            statusText = "精修完成，预计花费 ¥\(String(format: "%.2f", result.costEstimateYuan))"
        } catch {
            errorText = "云端精修失败：\(error.localizedDescription)"
        }
    }

    private func exportMarkdown() {
        guard let session else { return }
        guard let url = store.exportMarkdown(session) else {
            errorText = "导出失败"
            return
        }
        exportURL = url
        showExport = true
    }
}

// MARK: - 子视图

private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(level > 0.8 ? Color.red : Color.green)
                    .frame(width: geo.size.width * CGFloat(min(max(level, 0), 1)))
            }
        }
    }
}

private struct AnswerCard: View {
    let answer: QAAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("提问")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .clipShape(Capsule())
                Text(String(format: "把握 %.0f%%", answer.confidence * 100))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(answer.source)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if !answer.question.isEmpty {
                Text(answer.question)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Text(answer.answer)
                .font(.body)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// UIActivityViewController 的 SwiftUI 包装。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
