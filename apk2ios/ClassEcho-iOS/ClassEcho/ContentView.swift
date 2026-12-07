import SwiftUI

/// 根视图：课程列表 + 新建入口。对应 Android 版首页（课程管理）。
struct ContentView: View {

    @EnvironmentObject private var store: SessionStore

    @State private var showNew = false
    @State private var newTitle = ""

    var body: some View {
        NavigationStack {
            Group {
                if store.sessions.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("课堂回声")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ClassroomView()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.and.mic")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("还没有课程")
                .font(.title3.weight(.semibold))
            Text("点右上角开始一节新课：实时字幕、课堂提问自动作答、课后总结。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            NavigationLink {
                ClassroomView()
            } label: {
                Label("开始上课", systemImage: "mic.circle.fill")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List {
            ForEach(store.sessions) { session in
                NavigationLink {
                    SessionDetailView(sessionID: session.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.title)
                            .font(.headline)
                        HStack(spacing: 10) {
                            Text("\(session.wordCount) 字")
                            Text("\(session.segments.count) 段")
                            if !session.answers.isEmpty {
                                Text("\(session.answers.count) 次提问")
                            }
                            if !session.summaryMarkdown.isEmpty {
                                Label("已总结", systemImage: "checkmark.seal.fill")
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .onDelete { offsets in
                let targets = offsets.map { store.sessions[$0] }
                targets.forEach { store.delete($0) }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// 课程详情：转写 / 提问 / 总结三段。
struct SessionDetailView: View {

    @EnvironmentObject private var store: SessionStore
    let sessionID: UUID

    @State private var exportURL: URL?
    @State private var showExport = false

    private var session: CourseSession? {
        store.sessions.first { $0.id == sessionID }
    }

    var body: some View {
        if let session {
            List {
                Section("概览") {
                    LabeledContent("时长", value: durationLabel(session.durationMs))
                    LabeledContent("字数", value: "\(session.wordCount)")
                    LabeledContent("提问", value: "\(session.answers.count) 次")
                }

                if !session.summaryMarkdown.isEmpty {
                    Section("总结") {
                        Text(LocalizedStringKey(session.summaryMarkdown))
                            .font(.callout)
                    }
                }

                if !session.answers.isEmpty {
                    Section("课堂提问") {
                        ForEach(session.answers) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.question)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(item.answer)
                                Text(String(format: "把握 %.0f%% · %@", item.confidence * 100, item.source))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("转写全文") {
                    ForEach(session.segments) { segment in
                        HStack(alignment: .top, spacing: 8) {
                            Text(segment.timeLabel)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .frame(width: 44, alignment: .leading)
                            Text(segment.text)
                        }
                    }
                }
            }
            .navigationTitle(session.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportURL = store.exportMarkdown(session)
                        showExport = exportURL != nil
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .sheet(isPresented: $showExport) {
                if let exportURL { ShareSheet(items: [exportURL]) }
            }
        } else {
            ContentUnavailableView("课程不存在", systemImage: "questionmark.folder")
        }
    }

    private func durationLabel(_ ms: Int) -> String {
        String(format: "%d 分 %02d 秒", ms / 60000, ms / 1000 % 60)
    }
}
