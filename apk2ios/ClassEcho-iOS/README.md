# ClassEcho iOS（SwiftUI 重写版）

Android 原生应用 [ClassEcho](https://github.com/jason121233/ClassEcho) 的 iOS 重写工程。
零第三方依赖，Swift 5 / SwiftUI，最低 iOS 16.0。

## 这不是「APK 转 IPA」

原仓库是纯 Kotlin + Jetpack Compose + 原生 `.so`，没有 Flutter / RN / WebView 容器，
`README.md` 明确写着「只支持 Android」。DEX 字节码进不了 iOS，所以这里是按原版行为
**用 Swift 重写 UI 与音频/存储层**，模型权重、知识库、prompt、云端接口 100% 复用。

迁移分析与三档方案见 [`../ClassEcho-iOS-PORTING.md`](../ClassEcho-iOS-PORTING.md)。

## 已实现（A 档：最小可用）

| 能力 | Android 原版 | 本工程 |
| --- | --- | --- |
| 录音 | MediaCodec + AudioRecord | `AVAudioEngine` tap + `AVAssetWriter`，64 kbps AAC m4a，10 分钟滚动分片 |
| 实时字幕 | sherpa-onnx 本地 SenseVoice + silero VAD | 系统 `SFSpeechRecognizer`（可开 `requiresOnDeviceRecognition` 离线） |
| 断句 | SubtitleManager 强制切句 | 「断句」按钮手动切 + 识别器 `isFinal` 自动切 |
| 课堂作答 | QaPrompts + 知识库检索 + 云端 LLM | `QAEngine`：疑问词粗筛 → 知识库检索 → 一次调用「判定+作答」 |
| 课程总结 | SummarizeLectureUseCase Map-Reduce | `SummaryEngine`：常量与 prompt 原文照搬（120/3000/1400/2） |
| 翻译 | LLMClient.translate | `LLMClient.translate` |
| 云端精修 | OpenAiCloudTranscriber（>25 MB 切片、偏移累加、¥0.006/分） | `CloudTranscriber`：同逻辑 |
| 知识库 | 26 个学科包 + basic | 原样拷进 `Resources/`，`KnowledgeStore` 直接读 |
| API Key | Android Keystore | `KeychainStore`（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`） |
| 会话存储 | Room | `Documents/sessions-index.json` + `Documents/sessions/<id>/part-NN.m4a` |
| 导出 | Markdown | Markdown + 系统分享面板 |

**未做**（B/C 档，见 PORTING.md）：本地 sherpa-onnx SenseVoice 识别、Core ML silero VAD、
本地小模型 QA（llama.cpp + Metal）、LaTeX 公式渲染、液态玻璃动效。

## 目录

```
ClassEcho-iOS/
├── ClassEcho.xcodeproj/          # 由 tools/gen_classecho_ios.py 生成
│   ├── project.pbxproj
│   └── xcshareddata/xcschemes/ClassEcho.xcscheme
├── ClassEcho/                     # 14 个 Swift 源文件
│   ├── ClassEchoApp.swift         # @main + 三个 EnvironmentObject
│   ├── Models.swift               # TranscriptSegment / QAAnswer / CourseSession / KnowledgeEntry
│   ├── AppSettings.swift          # 12 家 LLM 服务商、Keychain 存 Key
│   ├── KeychainStore.swift
│   ├── KnowledgeStore.swift       # 读 Bundle 里 knowledge*.json，title×3/tags×2/content×1 打分
│   ├── LLMClient.swift            # OpenAI 兼容 + Claude messages + SSE 流式
│   ├── QAEngine.swift             # QaPrompts 原文 + 疑问词粗筛
│   ├── SummaryEngine.swift        # Map-Reduce
│   ├── CloudTranscriber.swift     # multipart /audio/transcriptions
│   ├── AudioCaptureEngine.swift   # 录音 + 识别 + 分片
│   ├── SessionStore.swift         # JSON 持久化 + 导出
│   ├── ContentView.swift          # 会话列表 / 详情
│   ├── ClassroomView.swift        # 课堂主界面
│   ├── SettingsView.swift         # 设置
│   ├── Info.plist                 # 麦克风 / 语音识别 / 后台音频 / 横竖屏
│   └── Assets.xcassets/
├── Resources/
│   ├── knowledge/basic.json       # 原仓库 assets，零转换
│   └── knowledge-packs/*.json     # 26 个学科包
└── build_ipa.sh                   # macOS 上出未签名 IPA
```

## 出包：两条路

### 1. GitHub Actions（推荐，全程免 Mac）

仓库根目录已有 `.github/workflows/build-unsigned-ipa.yml`（`macos-14` runner，Apple Silicon）。
推上去后 Actions → **build-unsigned-ipa** → Run workflow，产物 `ClassEcho-unsigned-ipa`
下载即可。

```bash
git add apk2ios/ClassEcho-iOS .github/workflows/build-unsigned-ipa.yml
git commit -m "ClassEcho iOS: SwiftUI rewrite + unsigned IPA CI"
git push
```

### 2. 本机 Mac

```bash
cd apk2ios/ClassEcho-iOS
bash build_ipa.sh        # → ClassEcho-unsigned.ipa
```

需要 Xcode 14+（含 iOS SDK）。脚本显式 `CODE_SIGNING_ALLOWED=NO`，不需要开发者账号。

## 装到 iPhone

未签名 IPA 用手机端签名工具重签安装：

- **TrollStore**（iOS 14.0–16.6.1 部分版本）：直接吃 IPA，免证书永久有效
- **ESign / Feather / 全能签 / 爱思助手**：导入 IPA → 用自己的证书或免费个人证书签名 → 安装

免费个人证书 7 天过期，需要每 7 天重签一次；付费开发者证书 1 年。

## 首次使用

1. 打开「设置」→ 大模型：选服务商（DeepSeek / 通义千问 / 智谱 / MiniMax / OpenAI / Claude / OpenRouter / Gemini / SiliconFlow / Agnes / MiMo / 自定义），填 API Key，点「测试连接」
2. 语音识别：选语言（默认 `zh-CN`）；要离线就在系统「设置 → 通用 → 键盘 → 听写」下载对应语言包，然后打开「仅用离线识别」
3. 学科知识包：勾选这学期要用的（默认全开 26 个）
4. 课堂页点「开始上课」→ 授予麦克风与语音识别权限

## 重新生成工程

改了 Swift 文件清单、资源或 Info.plist 后：

```bash
cd apk2ios
python tools/gen_classecho_ios.py              # 重新生成 pbxproj / Info.plist / 资源 / 脚本 / CI
PYTHONIOENCODING=utf-8 python tools/pbxproj_check.py ClassEcho-iOS   # 静态校验
```

校验器会检查 OpenStep plist 词法、object 引用完整性、fileRef 是否落盘、
Info.plist 必需键、scheme XML。**它不能替代真实编译**——首次在 Mac 上
`xcodebuild` 时若有 Swift 编译错误，按报错修即可，工程结构本身已经过校验。

## 已知限制

- 识别用的是系统 `SFSpeechRecognizer`，单次连续识别有约 1 分钟的时长上限（iOS 限制），
  长时间课堂需依赖自动重启；录音本身不受影响（10 分钟一片长期保留）。
- 离线识别质量取决于系统语言包，不如原版 SenseVoice 模型。
- 26 个知识包全开时内存占用约 20 MB，不需要时请在设置里关掉。
