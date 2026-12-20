import AVFoundation
import Speech
import UIKit

/// 本体アプリで録音する予備の方式の待機のしかた。
/// 主役はキーボード内の WKWebView で録音する方式（Keyboard/WebAudioCapture.swift）で、本体アプリは使わない。
/// ここに残したのは、実機でバックグラウンドからの録音に成功した 2 方式だけ（README.md の検証結果を参照）。
enum StandbyMode: String, CaseIterable, Identifiable {
    /// 無音再生に加えて PiP の小窓を出しておき、録音時だけマイクを開く。待機中はマイクオフ
    case pip
    /// マイクを開きっぱなしにして、録音時だけ音声を使う（オレンジ表示が出続ける）
    case micAlwaysOn

    var id: String { rawValue }
    var label: String {
        switch self {
        case .pip: return "PiP で待機"
        case .micAlwaysOn: return "マイク常時オン"
        }
    }
}

/// マイクの音声を受け取るシンク。オーディオスレッドから呼ばれるので MainActor にしない。
final class CaptureSink: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var frames: AVAudioFramePosition = 0
    private var peak: Float = 0
    private var sampleRate: Double = 0

    func begin(request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        self.request = request
        frames = 0
        peak = 0
        active = true
    }

    /// 返り値: (録音秒数, 最大音量 0〜1)
    func end() -> (seconds: Double, peak: Float) {
        lock.lock(); defer { lock.unlock() }
        active = false
        request = nil
        let sec = sampleRate > 0 ? Double(frames) / sampleRate : 0
        return (sec, peak)
    }

    func installTap(on node: AVAudioInputNode) throws {
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "PoC", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "入力フォーマットが無効 (sampleRate=\(format.sampleRate))"])
        }
        sampleRate = format.sampleRate
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.consume(buffer)
        }
    }

    private func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        let n = Int(buffer.frameLength)
        frames += AVAudioFramePosition(n)
        if let ch = buffer.floatChannelData?[0] {
            for i in 0..<n { peak = max(peak, abs(ch[i])) }
        }
        request?.append(buffer)
    }
}

/// 本体アプリ側の音声処理（予備の方式）。UI 更新のため main スレッドから呼ぶこと。
final class AudioController: ObservableObject {
    static let shared = AudioController()

    @Published private(set) var state: HostState = .notRunning
    @Published var mode: StandbyMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "standbyMode") }
    }

    private let session = AVAudioSession.sharedInstance()
    private let sink = CaptureSink()
    private let notifier = DarwinNotifier()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))

    private var keepAliveEngine: AVAudioEngine?
    private var micEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var heartbeatTimer: Timer?
    private var lastRecording: (seconds: Double, peak: Float) = (0, 0)
    private var cycleID = UUID()

    private init() {
        mode = StandbyMode(rawValue: UserDefaults.standard.string(forKey: "standbyMode") ?? "") ?? .pip

        PiPController.shared.statusText = { [weak self] in
            "TypelessPoC\n\(self?.state.label ?? "")"
        }
        notifier.observe(.start) { [weak self] in self?.startRecording(trigger: "キーボード") }
        notifier.observe(.stop) { [weak self] in self?.stopRecording() }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            SharedLog.add("app", "⚠️ オーディオ割り込み: \(type == .began ? "開始" : "終了")")
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in SharedLog.add("app", "→ バックグラウンドへ") }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in SharedLog.add("app", "→ フォアグラウンドへ") }
    }

    // MARK: - 権限

    /// Web 方式（キーボード内）も、このアプリで取った権限を使う
    func requestPermissions() {
        AVAudioApplication.requestRecordPermission { ok in
            SharedLog.add("app", "マイク権限: \(ok ? "許可" : "拒否")")
        }
        SFSpeechRecognizer.requestAuthorization { status in
            SharedLog.add("app", "音声認識権限: \(status == .authorized ? "許可" : "未許可(\(status.rawValue))")")
        }
    }

    // MARK: - 待機

    /// フォアグラウンドで呼ぶこと（PiP はフォアグラウンドからしか始められない）
    func startStandby() {
        guard state == .notRunning || state == .error else {
            SharedLog.add("app", "待機は既に開始済み (\(state.rawValue))")
            return
        }
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
            switch mode {
            case .pip:
                try startKeepAlive()
                PiPController.shared.start()
            case .micAlwaysOn:
                try startMicEngine()
            }
            startHeartbeat()
            setState(.standby)
            SharedLog.add("app", "✅ 待機開始 mode=\(mode.rawValue) appState=\(appStateText)")
        } catch {
            SharedLog.add("app", "❌ 待機開始に失敗: \(describe(error))")
            setState(.error)
        }
    }

    func stopStandby() {
        if state == .recording { _ = sink.end() }
        stopMicEngine()
        keepAliveEngine?.stop()
        keepAliveEngine = nil
        PiPController.shared.stop()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        PoC.defaults?.set(0, forKey: PoC.Key.heartbeat)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        setState(.notRunning)
        SharedLog.add("app", "待機を停止")
    }

    /// 無音を鳴らし続けて、Background Modes(audio) でアプリを生かしておく。
    /// これだけではバックグラウンドからマイクを開けない（PiP の小窓が要る）。
    private func startKeepAlive() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = buffer.frameCapacity
        if let ch = buffer.floatChannelData?[0] {
            ch.update(repeating: 0, count: Int(buffer.frameLength))
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        keepAliveEngine = engine
    }

    private func startMicEngine() throws {
        guard micEngine == nil else { return }
        let engine = AVAudioEngine()
        try sink.installTap(on: engine.inputNode)
        engine.prepare()
        try engine.start()
        micEngine = engine
    }

    private func stopMicEngine() {
        guard let engine = micEngine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        micEngine = nil
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        let beat = { PoC.defaults?.set(Date().timeIntervalSince1970, forKey: PoC.Key.heartbeat) }
        beat()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in beat() }
    }

    // MARK: - 録音

    func startRecording(trigger: String) {
        guard state == .standby else {
            SharedLog.add("app", "録音開始を無視 (state=\(state.rawValue))")
            return
        }
        SharedLog.add("app", "🎙 録音開始リクエスト from \(trigger) appState=\(appStateText)")

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        if recognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request
        sink.begin(request: request)

        if mode == .pip {
            do {
                try startMicEngine()
                SharedLog.add("app", "✅ マイク起動成功 pip=\(PiPController.shared.isActive) appState=\(appStateText)")
            } catch {
                SharedLog.add("app", "❌ マイク起動失敗 pip=\(PiPController.shared.isActive) appState=\(appStateText): \(describe(error))")
                _ = sink.end()
                recognitionRequest = nil
                setState(.standby)
                publish(text: "[PoC] マイク起動失敗: \(describe(error))")
                return
            }
        }

        setState(.recording)

        guard let recognizer, SFSpeechRecognizer.authorizationStatus() == .authorized else {
            SharedLog.add("app", "音声認識が使えないため、録音の統計だけ返します")
            recognitionTask = nil
            return
        }
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.state == .transcribing else { return }
                if let result, result.isFinal {
                    self.finish(text: result.bestTranscription.formattedString)
                } else if let error {
                    SharedLog.add("app", "音声認識エラー: \(error.localizedDescription)")
                    self.finish(text: nil)
                }
            }
        }
    }

    func stopRecording() {
        guard state == .recording else {
            SharedLog.add("app", "停止を無視 (state=\(state.rawValue))")
            return
        }
        lastRecording = sink.end()
        let cycle = UUID()
        cycleID = cycle
        if mode == .pip { stopMicEngine() }
        SharedLog.add("app", String(format: "⏹ 停止 %.1f秒 peak=%.3f appState=%@",
                                    lastRecording.seconds, lastRecording.peak, appStateText))
        setState(.transcribing)

        if recognitionTask == nil {
            finish(text: nil)
            return
        }
        recognitionRequest?.endAudio()
        // 認識が返ってこない場合の保険
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.state == .transcribing, self.cycleID == cycle else { return }
            SharedLog.add("app", "音声認識タイムアウト")
            self.recognitionTask?.cancel()
            self.finish(text: nil)
        }
    }

    private func finish(text: String?) {
        recognitionTask = nil
        recognitionRequest = nil
        let stats = String(format: "%.1f秒 peak=%.2f", lastRecording.seconds, lastRecording.peak)
        if let text, !text.isEmpty {
            SharedLog.add("app", "📝 認識結果: \(text) (\(stats))")
            publish(text: text)
        } else {
            publish(text: "[PoC 録音 \(stats)]")
        }
        setState(.standby)
    }

    private func publish(text: String) {
        PoC.defaults?.set(text, forKey: PoC.Key.resultText)
        PoC.defaults?.set(UUID().uuidString, forKey: PoC.Key.resultID)
    }

    // MARK: - 状態

    private func setState(_ newState: HostState) {
        state = newState
        PoC.defaults?.set(newState.rawValue, forKey: PoC.Key.state)
        DarwinNotifier.post(.stateChanged)
    }

    /// エラーを domain / code / FourCC 付きで書き出す（例: 'what' はバックグラウンドからの録音開始が拒否されたとき）
    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        var text = "\(ns.domain) \(ns.code)"
        let c = UInt32(truncatingIfNeeded: ns.code)
        let bytes = [24, 16, 8, 0].map { UInt8((c >> UInt32($0)) & 0xFF) }
        if bytes.allSatisfy({ (0x20...0x7E).contains($0) }) {
            text += " '\(String(decoding: bytes, as: UTF8.self))'"
        }
        return text
    }

    private var appStateText: String {
        switch UIApplication.shared.applicationState {
        case .active: return "foreground"
        case .inactive: return "inactive"
        case .background: return "BACKGROUND"
        @unknown default: return "unknown"
        }
    }
}
