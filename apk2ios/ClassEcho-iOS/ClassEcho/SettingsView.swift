import SwiftUI

/// 设置页。对应 Android 版 ApiSettingsScreen + CloudAsrSettingsScreen +
/// CloudTranslationSettingsScreen + 学科包选择。
///
/// 切换服务商时自动填充默认 URL 与模型（与原版行为一致），并提供连接测试。
struct SettingsView: View {

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var knowledge: KnowledgeStore

    @State private var isTesting = false
    @State private var testResult: String?
    @State private var testSucceeded = false

    var body: some View {
        Form {
            llmSection
            asrSection
            behaviorSection
            knowledgeSection
            aboutSection
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { knowledge.apply(enabled: settings.enabledPacks) }
    }

    // MARK: - 大模型

    private var llmSection: some View {
        Section {
            Picker("服务商", selection: Binding(
                get: { settings.provider },
                set: { settings.select(provider: $0) }
            )) {
                ForEach(LLMProvider.allCases) { provider in
                    Text(provider.rawValue).tag(provider)
                }
            }

            TextField("Base URL", text: $settings.baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)

            if settings.provider.models.isEmpty {
                TextField("模型名称", text: $settings.model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                Picker("模型", selection: $settings.model) {
                    ForEach(settings.provider.models, id: \.self) { Text($0).tag($0) }
                }
            }

            SecureField("API Key", text: $settings.apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button {
                Task { await testConnection() }
            } label: {
                HStack {
                    Label("测试连接", systemImage: "bolt.horizontal.circle")
                    Spacer()
                    if isTesting { ProgressView() }
                }
            }
            .disabled(isTesting || !settings.isLLMConfigured)

            if let testResult {
                Text(testResult)
                    .font(.caption)
                    .foregroundStyle(testSucceeded ? .green : .red)
            }
        } header: {
            Text("大模型（答题 / 总结 / 翻译）")
        } footer: {
            Text("API Key 存在系统 Keychain（设备硬件保护，不随备份迁移）。")
        }
    }

    // MARK: - 识别

    private var asrSection: some View {
        Section {
            Picker("识别语言", selection: $settings.speechLocale) {
                Text("中文（普通话）").tag("zh-CN")
                Text("中文（粤语）").tag("zh-HK")
                Text("English (US)").tag("en-US")
                Text("English (UK)").tag("en-GB")
                Text("日本語").tag("ja-JP")
            }

            Toggle("优先离线识别", isOn: $settings.useOnDeviceASR)

            TextField("云端识别 Base URL", text: $settings.cloudAsrBaseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)

            TextField("云端识别模型", text: $settings.cloudAsrModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField("云端识别 API Key", text: $settings.cloudAsrAPIKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("语音识别")
        } footer: {
            Text("离线识别需要先在系统「设置 › 辅助功能 › 旁白 › 语音」下载对应语言包。未下载时自动回落到云端识别。")
        }
    }

    // MARK: - 行为

    private var behaviorSection: some View {
        Section {
            Toggle("课堂提问自动作答", isOn: $settings.qaEnabled)
            VStack(alignment: .leading) {
                Text("作答置信度门槛：\(Int(settings.qaMinConfidence * 100))%")
                Slider(value: $settings.qaMinConfidence, in: 0.2...0.9, step: 0.05)
            }
            Toggle("实时翻译", isOn: $settings.translateEnabled)
            if settings.translateEnabled {
                TextField("目标语言", text: $settings.translateTarget)
            }
        } header: {
            Text("课堂行为")
        } footer: {
            Text("低于门槛的答案不会弹出，避免误导。")
        }
    }

    // MARK: - 知识库

    private var knowledgeSection: some View {
        Section {
            ForEach(knowledge.availablePacks, id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { settings.enabledPacks.contains(name) },
                    set: { on in
                        if on { settings.enabledPacks.insert(name) }
                        else { settings.enabledPacks.remove(name) }
                        knowledge.apply(enabled: settings.enabledPacks)
                    }
                ))
            }
        } header: {
            Text("学科知识包（\(knowledge.entries.count) 条生效）")
        } footer: {
            Text("学科包与 Android 版完全一致，直接读 Bundle 里的 JSON。")
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: "1.0.0")
            LabeledContent("上游", value: "ClassEcho (Android)")
            LabeledContent("许可", value: "PolyForm Noncommercial")
        }
    }

    // MARK: - 测试

    private func testConnection() async {
        isTesting = true
        testResult = nil
        defer { isTesting = false }
        do {
            let reply = try await settings.llmClient.chat(system: nil, user: "只回复 OK")
            testSucceeded = true
            testResult = "连接成功：\(reply.prefix(40))"
        } catch {
            testSucceeded = false
            testResult = "失败：\(error.localizedDescription)"
        }
    }
}
