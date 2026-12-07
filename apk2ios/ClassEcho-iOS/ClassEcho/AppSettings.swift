import Foundation

/// LLM 服务商。移植自 `engine/.../translation/llm/LLMClient.kt` 的 `LLMProvider`。
enum LLMProvider: String, CaseIterable, Identifiable, Codable {
    case openAI = "OpenAI"
    case openRouter = "OpenRouter"
    case claude = "Claude"
    case deepSeek = "DeepSeek"
    case zhipu = "智谱"
    case qwen = "通义千问"
    case minimax = "MiniMax"
    case mimo = "小米 MiMo"
    case gemini = "Gemini"
    case agnes = "Agnes AI"
    case siliconFlow = "SiliconFlow"
    case custom = "自定义"

    var id: String { rawValue }

    /// Claude 用独立的 Messages API，请求体和鉴权头都不同。
    var usesClaudeAPI: Bool { self == .claude }

    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .claude: return "https://api.anthropic.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .minimax: return "https://api.minimax.chat/v1"
        case .mimo: return "https://api.mimo.xiaomi.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .agnes: return "https://apihub.agnes-ai.com/v1"
        case .siliconFlow: return "https://api.siliconflow.cn/v1"
        case .custom: return ""
        }
    }

    var chatPath: String {
        usesClaudeAPI ? "/messages" : "/chat/completions"
    }

    var models: [String] {
        switch self {
        case .openAI:
            return ["gpt-5.1", "gpt-5", "gpt-5-mini", "gpt-4.1", "gpt-4o", "gpt-4o-mini"]
        case .openRouter:
            return ["openai/gpt-5.1", "anthropic/claude-sonnet-4-6",
                    "deepseek/deepseek-chat", "google/gemini-2.5-flash",
                    "qwen/qwen3-235b-a22b", "z-ai/glm-5",
                    "meta-llama/llama-3.3-70b-instruct:free"]
        case .claude:
            return ["claude-sonnet-4-6", "claude-opus-4-1", "claude-haiku-4-5"]
        case .deepSeek:
            return ["deepseek-chat", "deepseek-reasoner"]
        case .zhipu:
            return ["glm-4.6", "glm-4.5-air", "glm-4-flash"]
        case .qwen:
            return ["qwen3-max", "qwen-plus", "qwen-turbo"]
        case .minimax:
            return ["MiniMax-M2", "abab6.5s-chat"]
        case .mimo:
            return ["mimo-7b-instruct"]
        case .gemini:
            return ["gemini-2.5-pro", "gemini-2.5-flash"]
        case .agnes:
            return ["agnes-1.5-pro", "agnes-1.5-flash"]
        case .siliconFlow:
            return ["Qwen/Qwen3-235B-A22B", "deepseek-ai/DeepSeek-V3"]
        case .custom:
            return []
        }
    }
}

/// 全局设置。对应 Android 版 `SettingsDataStore` + `SettingsViewModel`。
/// 非敏感项进 UserDefaults，API Key 进 Keychain。
@MainActor
final class AppSettings: ObservableObject {

    // MARK: 大模型（翻译 / 答题 / 总结）

    @Published var provider: LLMProvider { didSet { persist() } }
    @Published var baseURL: String { didSet { persist() } }
    @Published var model: String { didSet { persist() } }
    @Published var apiKey: String { didSet { persistKey() } }

    // MARK: 云端精修识别（OpenAI 兼容 /audio/transcriptions）

    @Published var cloudAsrBaseURL: String { didSet { persist() } }
    @Published var cloudAsrModel: String { didSet { persist() } }
    @Published var cloudAsrAPIKey: String { didSet { persistKey() } }

    // MARK: 行为开关

    @Published var qaEnabled: Bool { didSet { persist() } }
    @Published var qaMinConfidence: Double { didSet { persist() } }
    @Published var translateEnabled: Bool { didSet { persist() } }
    @Published var translateTarget: String { didSet { persist() } }
    @Published var speechLocale: String { didSet { persist() } }
    @Published var useOnDeviceASR: Bool { didSet { persist() } }
    /// 启用的学科包文件名（不含 .json），对应 Bundle 内 knowledge-packs/
    @Published var enabledPacks: Set<String> { didSet { persist() } }

    private let defaults = UserDefaults.standard
    private let keychain = KeychainStore()

    private enum Key {
        static let provider = "llm.provider"
        static let baseURL = "llm.baseURL"
        static let model = "llm.model"
        static let apiKey = "llm.apiKey"
        static let asrBaseURL = "asr.baseURL"
        static let asrModel = "asr.model"
        static let asrAPIKey = "asr.apiKey"
        static let qaEnabled = "qa.enabled"
        static let qaMinConfidence = "qa.minConfidence"
        static let translateEnabled = "translate.enabled"
        static let translateTarget = "translate.target"
        static let speechLocale = "speech.locale"
        static let onDeviceASR = "speech.onDevice"
        static let enabledPacks = "knowledge.enabledPacks"
    }

    init() {
        let providerRaw = defaults.string(forKey: Key.provider) ?? LLMProvider.deepSeek.rawValue
        let provider = LLMProvider(rawValue: providerRaw) ?? .deepSeek
        self.provider = provider
        self.baseURL = defaults.string(forKey: Key.baseURL) ?? provider.defaultBaseURL
        self.model = defaults.string(forKey: Key.model) ?? (provider.models.first ?? "")
        self.apiKey = keychain.get(Key.apiKey) ?? ""

        self.cloudAsrBaseURL = defaults.string(forKey: Key.asrBaseURL) ?? "https://api.openai.com/v1"
        self.cloudAsrModel = defaults.string(forKey: Key.asrModel) ?? "whisper-1"
        self.cloudAsrAPIKey = keychain.get(Key.asrAPIKey) ?? ""

        self.qaEnabled = defaults.object(forKey: Key.qaEnabled) as? Bool ?? true
        self.qaMinConfidence = defaults.object(forKey: Key.qaMinConfidence) as? Double ?? 0.45
        self.translateEnabled = defaults.object(forKey: Key.translateEnabled) as? Bool ?? false
        self.translateTarget = defaults.string(forKey: Key.translateTarget) ?? "英语"
        self.speechLocale = defaults.string(forKey: Key.speechLocale) ?? "zh-CN"
        self.useOnDeviceASR = defaults.object(forKey: Key.onDeviceASR) as? Bool ?? true
        let packs = defaults.stringArray(forKey: Key.enabledPacks) ?? []
        self.enabledPacks = Set(packs)
    }

    // MARK: 便捷方法

    /// 切换服务商时自动填充默认 URL 和模型（与 Android 版 ApiSettingsScreen 行为一致）。
    func select(provider newValue: LLMProvider) {
        provider = newValue
        if !newValue.defaultBaseURL.isEmpty {
            baseURL = newValue.defaultBaseURL
        }
        if let first = newValue.models.first, !newValue.models.contains(model) {
            model = first
        }
    }

    var llmClient: LLMClient {
        LLMClient(provider: provider, baseURL: baseURL, apiKey: apiKey, model: model)
    }

    var cloudTranscriber: CloudTranscriber {
        CloudTranscriber(baseURL: cloudAsrBaseURL, apiKey: cloudAsrAPIKey, model: cloudAsrModel)
    }

    var isLLMConfigured: Bool { llmClient.isConfigured }

    var isCloudASRConfigured: Bool {
        !cloudAsrBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !cloudAsrAPIKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: 持久化

    private func persist() {
        defaults.set(provider.rawValue, forKey: Key.provider)
        defaults.set(baseURL, forKey: Key.baseURL)
        defaults.set(model, forKey: Key.model)
        defaults.set(cloudAsrBaseURL, forKey: Key.asrBaseURL)
        defaults.set(cloudAsrModel, forKey: Key.asrModel)
        defaults.set(qaEnabled, forKey: Key.qaEnabled)
        defaults.set(qaMinConfidence, forKey: Key.qaMinConfidence)
        defaults.set(translateEnabled, forKey: Key.translateEnabled)
        defaults.set(translateTarget, forKey: Key.translateTarget)
        defaults.set(speechLocale, forKey: Key.speechLocale)
        defaults.set(useOnDeviceASR, forKey: Key.onDeviceASR)
        defaults.set(Array(enabledPacks).sorted(), forKey: Key.enabledPacks)
    }

    private func persistKey() {
        try? keychain.set(apiKey, for: Key.apiKey)
        try? keychain.set(cloudAsrAPIKey, for: Key.asrAPIKey)
    }
}
