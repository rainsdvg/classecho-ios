import Foundation

/// 课程总结（Map-Reduce）。移植自
/// `domain/.../usecase/summary/SummarizeLectureUseCase.kt`。
///
/// 原版流程：把整段转写按 CHUNK_SIZE 切片 → 每片 MAP 出结构化 JSON →
/// 多段 partial 用 REDUCE 合并成不重复、按时间顺序的总结。
///
/// 常量与 system prompt 原文照搬：
///   MIN_CHARS = 120   （短于此不送总结）
///   CHUNK_SIZE = 3000 （云端）
///   LOCAL_CHUNK_SIZE = 1400（本地小模型 3072 token 上下文）
///   LOCAL_REDUCE_BATCH = 2
struct SummaryEngine {

    let client: LLMClient
    let courseName: String

    static let minChars = 120
    static let chunkSize = 3000
    static let localChunkSize = 1400
    static let localReduceBatch = 2

    /// 原版 MAP_SYSTEM
    static let mapSystem = "你是课堂笔记整理助手。只提取原文出现的信息，禁止补充和推测。输出必须是合法 JSON。"

    /// 原版 REDUCE_SYSTEM
    static let reduceSystem = "你是课程总结编辑。把多段课堂笔记合并成一份不重复、按时间顺序的结构化总结。输出必须是合法 JSON。"

    struct Partial: Decodable {
        var title: String?
        var key_points: [String]?
        var definitions: [String]?
        var examples: [String]?
        var formulas: [String]?
    }

    // MARK: - 入口

    /// 返回 Markdown 总结。原文太短直接返回空串（原版 MIN_CHARS 门槛）。
    /// onProgress 不标 @Sendable：调用方在 @MainActor 上直接改 @State，
    /// 标了反而会因为捕获 View 的 self 产生并发告警。
    func summarize(transcript: String,
                   onProgress: (Double, String) -> Void) async throws -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= Self.minChars else { return "" }

        let chunks = Self.chunk(clean, size: Self.chunkSize)
        var partials: [String] = []
        for (index, chunk) in chunks.enumerated() {
            onProgress(0.05 + 0.7 * Double(index) / Double(chunks.count),
                       "整理片段 \(index + 1)/\(chunks.count)")
            let raw = try await client.chat(system: Self.mapSystem, user: chunk)
            partials.append(raw)
        }

        onProgress(0.8, "合并总结")
        let merged = try await client.chat(system: Self.reduceSystem,
                                          user: partials.joined(separator: "\n\n"))
        onProgress(1.0, "完成")
        return Self.renderMarkdown(from: merged, course: courseName)
    }

    // MARK: - 切片

    /// 按字数切片，尽量在句号/换行处断开，避免把一句话劈成两半。
    static func chunk(_ text: String, size: Int) -> [String] {
        guard text.count > size else { return [text] }
        var chunks: [String] = []
        var current = ""
        let separators: Set<Character> = ["。", "！", "？", "\n", ".", "!", "?"]
        for ch in text {
            current.append(ch)
            if current.count >= size, separators.contains(ch) {
                chunks.append(current)
                current = ""
            } else if current.count >= size + 200 {
                chunks.append(current)
                current = ""
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    // MARK: - 渲染

    private struct Final: Decodable {
        var title: String?
        var overview: String?
        var sections: [Section]?
        var key_points: [String]?
        var formulas: [String]?

        struct Section: Decodable {
            var heading: String?
            var points: [String]?
        }
    }

    static func renderMarkdown(from raw: String, course: String) -> String {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.range(of: "{"),
           let end = body.range(of: "}", options: .backwards) {
            body = String(body[start.lowerBound..<end.upperBound])
        }
        guard let data = body.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(Final.self, from: data) else {
            // 模型没按 JSON 返回时，兜底原样当 Markdown 用
            return "## \(course.isEmpty ? "课堂总结" : course)\n\n\(raw)"
        }

        var out: [String] = []
        out.append("## \(parsed.title ?? (course.isEmpty ? "课堂总结" : course))")
        if let overview = parsed.overview, !overview.isEmpty {
            out.append("\(overview)")
        }
        if let sections = parsed.sections, !sections.isEmpty {
            for section in sections {
                out.append("### \(section.heading ?? "要点")")
                for point in section.points ?? [] { out.append("- \(point)") }
            }
        }
        if let points = parsed.key_points, !points.isEmpty {
            out.append("### 重点")
            for point in points { out.append("- \(point)") }
        }
        if let formulas = parsed.formulas, !formulas.isEmpty {
            out.append("### 公式")
            for formula in formulas { out.append("- `\(formula)`") }
        }
        return out.joined(separator: "\n\n")
    }
}
