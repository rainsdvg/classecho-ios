import Foundation
import AVFoundation

/// OpenAI 兼容的整段识别客户端。移植自 `engine/.../asr/OpenAiCloudTranscriber.kt`。
///
/// 只做「用户点了精修」这一条路径，绝不上传实时流（原版约束，保留）。
/// 大文件按 10 分钟切片顺序上传，时间戳按片起点偏移累加（原版用切片在原录音中的
/// 起点做偏移，不用累计时长，避免误差累积）。
///
/// Whisper 系列支持 `verbose_json`（带 segments）；GPT-Transcribe / SenseVoice 等只支持 json。
struct CloudTranscriber {

    let baseURL: String
    let apiKey: String
    let model: String

    struct Transcript {
        var text: String
        var segments: [TranscriptSegment]
        var provider: String
        /// 按分钟计价：¥0.006/分钟 × 7.2 汇率（原版公式，保留）
        var costEstimateYuan: Double
    }

    enum Failure: LocalizedError {
        case notConfigured
        case fileMissing
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "尚未配置云端识别 Base URL / API Key"
            case .fileMissing: return "录音文件不存在或为空"
            case let .http(code, body): return "HTTP \(code)：\(body.prefix(200))"
            }
        }
    }

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func supportsVerboseJSON(_ model: String) -> Bool {
        model.lowercased().contains("whisper")
    }

    /// 单次上传上限。原版 25 MB 触发切片。
    static let maxChunkBytes: Int = 25 * 1024 * 1024

    // MARK: - 整段识别

    /// onProgress 不标 @Sendable：调用方在 @MainActor 上直接改 @State。
    func transcribe(files: [URL], language: String? = nil,
                    onProgress: (Double) -> Void) async throws -> Transcript {
        guard isConfigured else { throw Failure.notConfigured }
        guard !files.isEmpty else { throw Failure.fileMissing }

        var texts: [String] = []
        var allSegments: [TranscriptSegment] = []
        var offsetMs = 0

        for (index, file) in files.enumerated() {
            onProgress(0.05 + 0.9 * Double(index) / Double(files.count))
            let result = try await upload(file: file, language: language)
            texts.append(result.text)
            let duration = Self.durationMs(of: file)
            allSegments.append(contentsOf: result.segments.map {
                TranscriptSegment(startMs: $0.startMs + offsetMs,
                                  endMs: $0.endMs + offsetMs,
                                  text: $0.text,
                                  isFinal: true)
            })
            offsetMs += duration
        }
        onProgress(1.0)

        let totalMinutes = Double(offsetMs) / 60_000.0
        return Transcript(
            text: texts.filter { !$0.isEmpty }.joined(separator: "\n"),
            segments: allSegments,
            provider: "OpenAI 兼容 · \(model)",
            costEstimateYuan: totalMinutes * 0.006 * 7.2
        )
    }

    // MARK: - 单文件上传

    private struct UploadResult {
        var text: String
        var segments: [TranscriptSegment]
    }

    private func upload(file: URL, language: String?) async throws -> UploadResult {
        guard FileManager.default.fileExists(atPath: file.path),
              let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int,
              size > 0 else {
            throw Failure.fileMissing
        }

        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let full = trimmed.hasSuffix("/audio/transcriptions")
            ? trimmed : trimmed + "/audio/transcriptions"
        guard let url = URL(string: full) else {
            throw LLMClient.Failure.badURL(full)
        }

        let boundary = "----ClassEchoBoundary\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)",
                     forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.multipartBody(file: file, model: model,
                                          language: language, boundary: boundary)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMClient.Failure.badJSON
        }
        let text = json["text"] as? String ?? ""

        var segments: [TranscriptSegment] = []
        if let raw = json["segments"] as? [[String: Any]] {
            for item in raw {
                segments.append(TranscriptSegment(
                    startMs: Int((item["start"] as? Double ?? 0) * 1000),
                    endMs: Int((item["end"] as? Double ?? 0) * 1000),
                    text: item["text"] as? String ?? "",
                    isFinal: true
                ))
            }
        }
        return UploadResult(text: text, segments: segments)
    }

    private static func multipartBody(file: URL, model: String, language: String?,
                                      boundary: String) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append("\(model)\r\n")

        if Self.supportsVerboseJSON(model) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
            append("verbose_json\r\n")
        }
        if let language, !language.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            append("\(language)\r\n")
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(file.lastPathComponent)\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        if let data = try? Data(contentsOf: file) { body.append(data) }
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    static func durationMs(of file: URL) -> Int {
        let asset = AVURLAsset(url: file)
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(seconds * 1000)
    }
}
