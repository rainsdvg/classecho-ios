import Foundation

/// 课程会话持久化。对应 Android 版 Room（Course / Transcript / Summary 表）。
/// iOS 这里用 Documents 下的 JSON 文档，避免引入 Core Data 栈；
/// 音频分片按原样保留在 Documents/sessions/<uuid>/。
@MainActor
final class SessionStore: ObservableObject {

    @Published private(set) var sessions: [CourseSession] = []

    private var indexURL: URL {
        Self.documents.appendingPathComponent("sessions-index.json")
    }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        sessions = (try? decoder.decode([CourseSession].self, from: data)) ?? []
        sessions.sort { $0.createdAt > $1.createdAt }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(sessions) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    @discardableResult
    func create(title: String) -> CourseSession {
        let session = CourseSession(title: title.isEmpty ? defaultTitle() : title)
        sessions.insert(session, at: 0)
        save()
        return session
    }

    func update(_ session: CourseSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[index] = session
        save()
    }

    /// 某条会话的音频目录（与 AudioCaptureEngine.sessionFolder 是同一处）。
    static func audioFolder(for id: UUID) -> URL {
        documents
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func delete(_ session: CourseSession) {
        sessions.removeAll { $0.id == session.id }
        // 一并删除音频分片
        try? FileManager.default.removeItem(at: Self.audioFolder(for: session.id))
        save()
    }

    /// 导出 Markdown（原版支持课程导出 Markdown）。
    func exportMarkdown(_ session: CourseSession) -> URL? {
        var lines: [String] = []
        lines.append("# \(session.title)")
        lines.append("")
        lines.append("> 记录时间：\(Self.formatter.string(from: session.createdAt))")
        lines.append("> 时长：\(session.durationMs / 60000) 分 \(session.durationMs / 1000 % 60) 秒")
        lines.append("> 字数：\(session.wordCount)")
        lines.append("")
        if !session.summaryMarkdown.isEmpty {
            lines.append(session.summaryMarkdown)
            lines.append("")
        }
        if !session.answers.isEmpty {
            lines.append("## 课堂提问")
            lines.append("")
            for item in session.answers {
                lines.append("**Q：\(item.question)**")
                lines.append("")
                lines.append(item.answer)
                lines.append("")
            }
        }
        lines.append("## 转写全文")
        lines.append("")
        lines.append(session.transcriptText)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(session.title).md")
        guard let data = lines.joined(separator: "\n").data(using: .utf8) else { return nil }
        try? data.write(to: url, options: .atomic)
        return url
    }

    private func defaultTitle() -> String {
        "课程 \(Self.formatter.string(from: Date()))"
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}
