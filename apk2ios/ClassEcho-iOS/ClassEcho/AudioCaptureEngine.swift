import Foundation
import AVFoundation
import Speech

/// 录音 + 实时字幕引擎。
///
/// 对应 Android 版：AudioRecord 16 kHz PCM → Silero VAD → sherpa-onnx 流式 ASR。
/// iOS 最小可用版换用系统 Speech 框架（`SFSpeechRecognizer`），自带 VAD 与断句，
/// 可指定 `requiresOnDeviceRecognition` 走离线模型。
///
/// 录音走 AVAudioEngine 的 inputNode tap，同时把 buffer 写进 AVAssetWriter 做
/// AAC/m4a 落盘，对应 Android 版 MediaCodec 64 kbps 分片。
///
/// **已知差异**：Android 版靠前台 Service + 屏幕常亮能录一整节课；iOS 只有
/// `UIBackgroundModes: audio` 能在后台继续，且屏幕锁死后系统可能降质/中断。
/// 课堂场景建议保持前台 + `isIdleTimerDisabled`。
@MainActor
final class AudioCaptureEngine: NSObject, ObservableObject {

    enum State: Equatable {
        case idle
        case preparing
        case running
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var partialText: String = ""
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var recordedSeconds: Int = 0
    /// 当前录音分片文件（Documents/sessions/<uuid>/part-00.m4a）
    @Published private(set) var currentAudioFile: URL?

    /// 识别出完整一句时回调（已切回主线程）
    var onSegment: ((TranscriptSegment) -> Void)?
    /// 每 10 分钟滚动一个分片
    var onPartRotated: ((URL) -> Void)?

    private let engine = AVAudioEngine()
    /// 这两个属性在音频渲染线程（tap 回调）与主线程之间共享。
    /// `expectsMediaDataInRealTime = true` 时 `AVAssetWriterInput.append` 允许从
    /// 实时音频线程直接调用，AVAssetWriter 自身有内部锁，因此标为 nonisolated(unsafe)。
    private nonisolated(unsafe) var writer: AVAssetWriter?
    private nonisolated(unsafe) var writerInput: AVAssetWriterInput?
    /// 同上：tap 回调里要 append 到这个 request，SFSpeechAudioBufferRecognitionRequest
    /// 的 append 是线程安全的。
    private nonisolated(unsafe) var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var timer: Timer?

    private var segmentStart: Date?
    private var lastSegmentText: String = ""
    private var sessionFolder: URL
    private var partIndex = 0

    private static let partSeconds: TimeInterval = 600

    override init() {
        sessionFolder = Self.sessionFolder(for: UUID())
        super.init()
    }

    // MARK: - 目录

    /// 音频目录按 CourseSession.id 落盘，这样 SessionStore.delete 与云端精修
    /// 用的 `Documents/sessions/<session.id>/` 与录音写入的位置是同一个。
    static func sessionFolder(for id: UUID) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// 当前分片在其目录下的相对名（part-NN.m4a），供 SessionStore 记 audioFiles。
    var currentPartName: String? { currentAudioFile?.lastPathComponent }

    // MARK: - 权限

    static func requestPermissions() async -> Bool {
        let mic = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            if #available(iOS 17.0, *) {
                AVAudioApplication.requestRecordPermission { granted in
                    cont.resume(returning: granted)
                }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    cont.resume(returning: granted)
                }
            }
        }
        guard mic else { return false }
        let speech = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        return speech
    }

    // MARK: - 控制

    func start(sessionID: UUID, localeIdentifier: String, onDevice: Bool) async {
        guard state != .running, state != .preparing else { return }
        state = .preparing
        partialText = ""
        lastSegmentText = ""
        recordedSeconds = 0
        partIndex = 0
        sessionFolder = Self.sessionFolder(for: sessionID)
        try? FileManager.default.createDirectory(at: sessionFolder,
                                                 withIntermediateDirectories: true)

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.isAvailable else {
            state = .failed("系统语音识别不可用（语言包未下载或不支持 \(localeIdentifier)）")
            return
        }
        self.recognizer = recognizer

        do {
            try configureAudioSession()
            try startWriter()
            try startRecognition(onDevice: onDevice)
            engine.prepare()
            try engine.start()
            segmentStart = Date()
            state = .running
            startTimer()
        } catch {
            stop()
            state = .failed("启动失败：\(error.localizedDescription)")
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        finishWriter()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
    }

    /// 手动强制切句（Android 版也有「立即断句」按钮）。
    func flushSegment() {
        commitSegment(partialText)
    }

    // MARK: - 音频会话

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try session.setPreferredSampleRate(16_000)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 落盘

    private func startWriter() throws {
        let url = sessionFolder.appendingPathComponent(
            String(format: "part-%02d.m4a", partIndex))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.writerInput = input
        self.currentAudioFile = url
    }

    private func rotateWriter() {
        let finished = currentAudioFile
        finishWriter()
        partIndex += 1
        try? startWriter()
        // 回调给的是「刚写完的那一片」，不是新开的那一片。
        if let finished { onPartRotated?(finished) }
    }

    private func finishWriter() {
        guard let writer, let input = writerInput else { return }
        if input.isReadyForMoreMediaData { input.markAsFinished() }
        if writer.status == .writing {
            writer.finishWriting { }
        }
        self.writer = nil
        self.writerInput = nil
    }

    // MARK: - 识别

    private func startRecognition(onDevice: Bool) throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if onDevice, recognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        recognitionRequest = request

        guard let recognizer else { return }
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    self.partialText = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.commitSegment(self.partialText)
                    }
                }
                if let error {
                    // 正常结束/取消也会回调 error，忽略 NSError 域为取消的情况
                    let ns = error as NSError
                    if ns.domain != "kAFAssistantErrorDomain" || ns.code != 216 {
                        self.state = .failed("识别中断：\(error.localizedDescription)")
                    }
                }
            }
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.recognitionRequest?.append(buffer)
            self.appendToWriter(buffer)
            self.updateLevel(buffer)
        }
    }

    nonisolated private func appendToWriter(_ buffer: AVAudioPCMBuffer) {
        // tap 回调在音频渲染线程上，append 允许从该线程直接调用。
        guard let writer, let input = writerInput, writer.status == .writing,
              input.isReadyForMoreMediaData else { return }
        input.append(buffer)
    }

    nonisolated private func updateLevel(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += channel[i] * channel[i] }
        let rms = sqrt(sum / Float(max(count, 1)))
        Task { @MainActor [weak self] in
            self?.audioLevel = min(max(rms * 6, 0), 1)
        }
    }

    // MARK: - 断句

    private func commitSegment(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastSegmentText else {
            partialText = ""
            return
        }
        lastSegmentText = trimmed
        let now = Date()
        let start = segmentStart ?? now
        let seg = TranscriptSegment(
            startMs: max(Int(now.timeIntervalSince(start) * 1000) - 6000, 0),
            endMs: Int(now.timeIntervalSince(start) * 1000),
            text: trimmed,
            isFinal: true
        )
        segmentStart = now
        partialText = ""
        onSegment?(seg)
    }

    // MARK: - 计时 / 分片

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.state == .running else { return }
                self.recordedSeconds += 1
                if Double(self.recordedSeconds) >= Self.partSeconds * Double(self.partIndex + 1) {
                    self.rotateWriter()
                }
            }
        }
    }

    // MARK: - 路径

    var sessionDirectory: URL { sessionFolder }
}
