import Foundation

/// 课堂答题引擎。移植自 `engine/.../qa/QaPrompts.kt`。
///
/// 原版流程：识别出老师一句话 → 判定是不是在提问 → 是则结合「上一问起」的上下文作答，
/// 输出合法 JSON（is_question / confidence / question / answer）。
///
/// iOS 版把「是否提问」的粗筛放在本地（正则 + 疑问词表，零成本、零延迟），
/// 命中才发云端一次请求，与原版 L3 的判定+作答合并为一次调用一致。
struct QAEngine {

    let client: LLMClient
    let knowledge: [KnowledgeEntry]
    let courseName: String
    /// 置信度低于此值时丢弃（对应 Android 版 qaMinConfidence）
    let minConfidence: Double

    /// 原版 QaPrompts.SYSTEM，原文照搬。
    static let systemPrompt = """
    你是课堂实时答题助手。你会收到「课堂上下文」和「老师刚问的一句话」。
    上下文通常从上一问开始，包含老师随后讲的定义、例子或推导，用来补全「它 / 这个 / 刚才说的」等指代。
    请完成两件事：
    1. 判断「老师刚问的一句话」是不是在向学生提问（或抛出需要回答的问题）；
    2. 如果是，结合上下文直接给出学生可以照着念的答案。

    判定为「是提问」的情况：
    - 疑问句：什么、为什么、怎么、是否、能不能、谁、哪里、多少、对不对……
    - 老师抛出问题让台下回答，例如「大家想想」「谁能回答」「这道题选什么」
    - 老师自问自答前的停顿问句，例如「那这是为什么呢？」

    判定为「不是提问」的情况：
    - 陈述句、定义、推导、举例、过渡语
    - 老师话没说完：「我们来看」「接下来」「这个……」
    - 纯语气词、点名、维持纪律
    -  rhetorical 反问且不需要学生回答（如「对不对？」作为口头禅）

    答案要求：
    - 只回答「老师刚问的一句话」，不要回答上下文里的旧问题；
    - 不超过 120 个汉字；
    - 第一句必须是直接结论，不要「好的」「这个问题」之类铺垫；
    - 上下文足以补全指代时，答案要具体到上下文中的概念；
    - 可以用「因为…」补一句理由；
    - 如果不确定，confidence 给低分，answer 说明「不确定」。

    只输出合法 JSON，不要 Markdown 代码块，不要解释：
    {
      "is_question": true,
      "confidence": 0.0,
      "question": "结合上下文，把老师的问题压缩成一句",
      "answer": "学生可以照着念的答案"
    }
    """

    /// 原版 QaPrompts.userPrompt 的等价实现。
    static func userPrompt(course: String, context: [String], utterance: String) -> String {
        var lines: [String] = []
        lines.append("课程：\(course.isEmpty ? "未知" : course)")
        lines.append("课堂上下文（从上一问开始，旧→新；只用于理解指代和课程进度）：")
        if context.isEmpty {
            lines.append("（无）")
        } else {
            for item in context { lines.append("- \(item)") }
        }
        lines.append("老师刚问：")
        lines.append(utterance)
        lines.append("注意：只回答「老师刚问」这一句，不要重复回答上下文里的旧问题。")
        return lines.joined(separator: "\n")
    }

    // MARK: - 本地粗筛

    /// 疑问词/提问句式表。命中才值得花一次 API 调用。
    private static let questionMarkers: [String] = [
        "什么", "为什么", "怎么", "怎样", "如何", "是否", "能不能", "可不可以",
        "谁", "哪里", "哪儿", "多少", "对不对", "是不是", "有没有", "哪", "吗", "呢",
        "大家想想", "谁能回答", "选什么", "为什么呢", "怎么办", "怎么说",
        "what", "why", "how", "who", "where", "when", "which",
    ]

    /// 判定一句话是否值得送云端。
    static func looksLikeQuestion(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("？") || lower.contains("?") { return true }
        for marker in questionMarkers where lower.contains(marker) {
            // 口头禅「对不对」单独出现不触发（对应原版「rhetorical 反问」规则）
            if marker == "对不对" && lower.replacingOccurrences(of: "对不对", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            return true
        }
        return false
    }

    // MARK: - 作答

    /// 返回 nil 表示这句话不是提问或不满足置信度门槛。
    func answer(utterance: String, context: [String]) async throws -> QAAnswer? {
        guard Self.looksLikeQuestion(utterance) else { return nil }
        guard client.isConfigured else { throw LLMClient.Failure.notConfigured }

        var user = Self.userPrompt(course: courseName, context: context, utterance: utterance)
        if !knowledge.isEmpty {
            let refs = knowledge.prefix(4).map { "【\($0.title)】\($0.content)" }
            user += "\n\n参考资料（只用于补充事实，不能编造）：\n" + refs.joined(separator: "\n")
        }

        let raw = try await client.chat(system: Self.systemPrompt, user: user)
        guard let parsed = Self.parse(raw) else { throw LLMClient.Failure.badJSON }
        guard parsed.isQuestion, parsed.confidence >= minConfidence else { return nil }
        return parsed
    }

    // MARK: - 解析

    private struct Raw: Decodable {
        let is_question: Bool?
        let confidence: Double?
        let question: String?
        let answer: String?
    }

    static func parse(_ text: String) -> QAAnswer? {
        // 容忍模型在 JSON 外面裹 ```json ... ```
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.range(of: "{"),
           let end = body.range(of: "}", options: .backwards) {
            body = String(body[start.lowerBound..<end.upperBound])
        }
        guard let data = body.data(using: .utf8),
              let raw = try? JSONDecoder().decode(Raw.self, from: data) else {
            return nil
        }
        return QAAnswer(
            question: raw.question ?? "",
            answer: raw.answer ?? "",
            confidence: raw.confidence ?? 0,
            isQuestion: raw.is_question ?? false,
            source: "云端"
        )
    }
}
