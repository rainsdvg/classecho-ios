import Foundation

/// LLM HTTP 客户端。移植自 `engine/.../translation/llm/LLMClient.kt`。
///
/// 与 Android 版一致的两套协议：
/// - OpenAI 兼容（OpenAI / OpenRouter / DeepSeek / 智谱 / 通义 / MiniMax / MiMo /
///   Gemini / Agnes / SiliconFlow / 自定义）：`POST {base}/chat/completions`，
///   `Authorization: Bearer {key}`。
/// - Claude（Messages API）：`POST {base}/messages`，
///   `x-api-key: {key}` + `anthropic-version: 2023-06-01`，请求体用 `system` 顶层字段。
///
/// 三个入口：translate / chat / chatStream（流式用 URLSession bytes 流解析 SSE）。
struct LLMClient {

    let provider: LLMProvider
    let baseURL: String
    let apiKey: String
    let model: String

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum Failure: LocalizedError {
        case notConfigured
        case badURL(String)
        case http(Int, String)
        case emptyReply
        case badJSON

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "尚未配置大模型 Base URL / API Key"
            case let .badURL(url): return "无效的地址：\(url)"
            case let .http(code, body): return "HTTP \(code)：\(body.prefix(200))"
            case .emptyReply: return "模型返回内容为空"
            case .badJSON: return "模型返回的不是合法 JSON"
            }
        }
    }

    // MARK: - 请求构造

    private func endpoint() throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = provider.chatPath
        let full = trimmed.hasSuffix(path) ? trimmed : trimmed + path
        guard let url = URL(string: full) else { throw Failure.badURL(full) }
        return url
    }

    private func makeRequest(body: [String: Any]) throws -> URLRequest {
        var req = URLRequest(url: try endpoint())
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider.usesClaudeAPI {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func payload(system: String?, user: String, stream: Bool) -> [String: Any] {
        if provider.usesClaudeAPI {
            var body: [String: Any] = [
                "model": model,
                "max_tokens": 2048,
                "messages": [["role": "user", "content": user]],
            ]
            if let system, !system.isEmpty { body["system"] = system }
            if stream { body["stream"] = true }
            return body
        } else {
            var messages: [[String: String]] = []
            if let system, !system.isEmpty { messages.append(["role": "system", "content": system]) }
            messages.append(["role": "user", "content": user])
            var body: [String: Any] = [
                "model": model,
                "messages": messages,
                "stream": stream,
            ]
            if stream { body["stream_options"] = ["include_usage": false] }
            return body
        }
    }

    // MARK: - 一次性调用

    func chat(system: String?, user: String) async throws -> String {
        guard isConfigured else { throw Failure.notConfigured }
        let req = try makeRequest(body: payload(system: system, user: user, stream: false))
        let (data, response) = try await URLSession.shared.data(for: req)
        try check(response: response, data: data)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if provider.usesClaudeAPI {
            if let content = json?["content"] as? [[String: Any]],
               let text = content.first?["text"] as? String {
                return text
            }
        } else {
            if let choices = json?["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let text = message["content"] as? String {
                return text
            }
        }
        throw Failure.emptyReply
    }

    /// 翻译入口：附加 systemPrompt 约束模型只做翻译（对应 Android 版 LLMClient.translate）。
    func translate(_ text: String, target: String) async throws -> String {
        let system = """
        你是专业翻译。把用户给出的文本翻译成\(target)。
        只输出译文，不要解释、不要加引号、不要复述原文。
        保留原文的专业术语和公式符号。
        """
        return try await chat(system: system, user: text)
    }

    // MARK: - 流式

    /// SSE 流式对话。逐 token 通过 `onToken` 回调，最终返回完整文本。
    func chatStream(system: String?, user: String,
                    onToken: @escaping @Sendable (String) -> Void) async throws -> String {
        guard isConfigured else { throw Failure.notConfigured }
        let req = try makeRequest(body: payload(system: system, user: user, stream: true))
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.http(http.statusCode, "流式请求被拒绝")
        }

        var full = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            var token = ""
            if provider.usesClaudeAPI {
                if let delta = json["delta"] as? [String: Any],
                   let text = delta["text"] as? String { token = text }
            } else {
                if let choices = json["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let text = delta["content"] as? String { token = text }
            }
            if !token.isEmpty {
                full += token
                onToken(token)
            }
        }
        return full
    }

    // MARK: - 校验

    private func check(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw Failure.http(http.statusCode, body)
        }
    }
}
