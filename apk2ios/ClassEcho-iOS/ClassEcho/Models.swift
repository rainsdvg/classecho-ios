import Foundation

/// 一条字幕片段。对应 Android 版 `domain/model/TranscriptSegment`。
struct TranscriptSegment: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var startMs: Int
    var endMs: Int
    var text: String
    var isFinal: Bool = true

    var startTime: TimeInterval { Double(startMs) / 1000.0 }

    var timeLabel: String {
        let s = startMs / 1000
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// 一次自动答题的结果。对应 Android 版 `QaPrompts` 的 JSON 输出。
struct QAAnswer: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var question: String
    var answer: String
    var confidence: Double
    var isQuestion: Bool
    /// "云端" / "本地"
    var source: String
}

/// 一节课。对应 Android 版 Room 的 Course + Transcript + Summary 三张表，
/// iOS 这里用单个 Codable 文档持久化，避免引入 Core Data 栈。
struct CourseSession: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    /// Documents 下的音频分片文件名（10 分钟一片，对应 Android 的 MediaCodec 分片）
    var audioFiles: [String] = []
    var segments: [TranscriptSegment] = []
    var answers: [QAAnswer] = []
    var summaryMarkdown: String = ""
    var durationMs: Int = 0

    var transcriptText: String {
        segments.map(\.text).joined(separator: "\n")
    }

    var wordCount: Int {
        transcriptText.replacingOccurrences(of: " ", with: "").count
    }
}

/// 知识库条目。格式与仓库 `app/src/main/assets/knowledge*/**.json` 完全一致，
/// 因此 26 个学科包原样拷进 Bundle 即可用，无需转换。
struct KnowledgeEntry: Codable, Hashable {
    var title: String
    var content: String
    var tags: String
}
