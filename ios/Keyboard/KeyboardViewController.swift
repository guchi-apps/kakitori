import AVFoundation
import Speech
import UIKit

/// 検証用の最小キーボード。
/// - 「🎙 話す」（主役）: キーボード内の見えない WKWebView で録音し、その場で文字起こしして入力する。本体アプリは使わない
/// - 「アプリ経由」（予備）: 本体アプリに録音開始・停止の合図を送り、結果のテキストを入力欄に入れる
final class KeyboardViewController: UIInputViewController {
    private let notifier = DarwinNotifier()
    private var lastSeenResultID: String?
    private var pollTimer: Timer?

    private let statusLabel = UILabel()
    private let micButton = UIButton(type: .system)
    private let logView = UITextView()
    private let nextKeyboardButton = UIButton(type: .system)

    // Web 方式（キーボード内の見えない WKWebView で getUserMedia を使い、本体アプリを通さずに録音する）
    private let webCapture = WebAudioCapture()
    private let webButton = UIButton(type: .system)
    private let webRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))
    private var webRequest: SFSpeechAudioBufferRecognitionRequest?
    private var webTask: SFSpeechRecognitionTask?
    private var webSamples = 0
    private var webPeakRMS: Float = 0
    private var webStartedAt: Date?
    private let webFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: WebAudioCapture.sampleRate, channels: 1, interleaved: true)!

    // MARK: - ライフサイクル

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        // 表示前に出ていた結果は入れない
        lastSeenResultID = PoC.defaults?.string(forKey: PoC.Key.resultID)
        notifier.observe(.stateChanged) { [weak self] in self?.refresh() }

        webCapture.onReady = { [weak self] in
            SharedLog.add("web", "WebView 準備完了")
            self?.renderWebButton()
        }
        webCapture.onStarted = { [weak self] in
            guard let self else { return }
            let ms = Int((Date().timeIntervalSince(self.webStartedAt ?? Date())) * 1000)
            SharedLog.add("web", "✅ マイク起動成功（\(ms)ms）")
        }
        webCapture.onAudio = { [weak self] data, rms in self?.appendWebAudio(data, rms: rms) }
        webCapture.onEnded = { [weak self] reason in self?.webCaptureEnded(reason) }
        if let root = inputView { webCapture.attach(to: root) }
    }

    deinit {
        MainActor.assumeIsolated { webCapture.tearDown() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        // heartbeat の途切れ（アプリが落ちた）を検知するため定期的にも更新
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
        if webCapture.isCapturing { webCapture.stop() }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey
    }

    // MARK: - 操作

    /// 予備: 本体アプリ経由で録音する
    @objc private func micTapped() {
        guard hasFullAccess else {
            statusLabel.text = "フルアクセスをオンにしてください"
            return
        }
        switch PoC.hostState {
        case .recording:
            SharedLog.add("kbd", "stop を送信")
            DarwinNotifier.post(.stop)
        case .transcribing:
            break
        case .standby:
            SharedLog.add("kbd", "start を送信（アプリはバックグラウンドで生存中）")
            DarwinNotifier.post(.start)
        case .notRunning, .error:
            SharedLog.add("kbd", "アプリが動いていないので起動する")
            let url = URL(string: "\(PoC.urlScheme)://activate?record=1")!
            if !openURL(url) {
                SharedLog.add("kbd", "❌ アプリを開けなかった")
                statusLabel.text = "アプリを開けませんでした。手動でアプリを開いて待機を開始してください"
            }
        }
    }

    // MARK: - Web 方式（主役）

    @objc private func webTapped() {
        webCapture.isCapturing ? stopWeb() : startWeb()
    }

    private func startWeb() {
        guard hasFullAccess else { statusLabel.text = "フルアクセスをオンにしてください"; return }
        guard webCapture.isReady else { statusLabel.text = "WebView の準備中です"; return }
        SharedLog.add("web", "録音開始 mic権限=\(AVAudioApplication.shared.recordPermission == .granted) " +
                      "音声認識権限=\(SFSpeechRecognizer.authorizationStatus() == .authorized)")
        webSamples = 0
        webPeakRMS = 0
        webStartedAt = Date()
        if let recognizer = webRecognizer, recognizer.isAvailable,
           SFSpeechRecognizer.authorizationStatus() == .authorized {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = false
            webRequest = request
            webTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async { self?.handleWebResult(result, error: error) }
            }
        } else {
            SharedLog.add("web", "音声認識が使えないため、録音の統計だけ出します")
        }
        webCapture.start()
        renderWebButton()
    }

    private func stopWeb() {
        webCapture.stop()
    }

    private func appendWebAudio(_ data: Data, rms: Float) {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0 else { return }
        webSamples += Int(frames)
        webPeakRMS = max(webPeakRMS, rms)
        statusLabel.text = String(format: "● 録音中 %.1f秒", Double(webSamples) / WebAudioCapture.sampleRate)
        guard let request = webRequest,
              let buffer = AVAudioPCMBuffer(pcmFormat: webFormat, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        data.withUnsafeBytes { raw in
            buffer.int16ChannelData![0].update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: Int(frames))
        }
        request.append(buffer)
    }

    private func webCaptureEnded(_ reason: String) {
        SharedLog.add("web", String(format: "⏹ 終了(%@) %.1f秒 rms最大=%.3f",
                                    reason, Double(webSamples) / WebAudioCapture.sampleRate, webPeakRMS))
        if let request = webRequest {
            request.endAudio()
        }
        renderWebButton()
    }

    private func handleWebResult(_ result: SFSpeechRecognitionResult?, error: Error?) {
        if let result, result.isFinal {
            let text = result.bestTranscription.formattedString
            SharedLog.add("web", "📝 認識結果: \(text)")
            textDocumentProxy.insertText(text)
            webTask = nil
            webRequest = nil
        } else if let error {
            SharedLog.add("web", "音声認識エラー: \(error.localizedDescription)")
            webTask = nil
            webRequest = nil
        }
        renderWebButton()
    }

    private func renderWebButton() {
        if webCapture.isCapturing {
            webButton.setTitle("■ 停止", for: .normal)
            webButton.backgroundColor = .systemRed
        } else {
            webButton.setTitle(webCapture.isReady ? "🎙 話す" : "準備中…", for: .normal)
            webButton.backgroundColor = .label
        }
    }

    @objc private func returnTapped() { textDocumentProxy.insertText("\n") }
    @objc private func deleteTapped() { textDocumentProxy.deleteBackward() }

    // MARK: - 状態の反映

    private func refresh() {
        let state = PoC.hostState
        if !webCapture.isCapturing {
            statusLabel.text = hasFullAccess ? "アプリ経由: \(state.label)" : "フルアクセスをオンにしてください"
        }
        let title: String
        switch state {
        case .recording: title = "■ 停止（アプリ経由）"
        case .transcribing: title = "…"
        default: title = "アプリ経由"
        }
        micButton.setTitle(title, for: .normal)
        micButton.backgroundColor = state == .recording ? .systemRed : .secondarySystemFill

        if let id = PoC.defaults?.string(forKey: PoC.Key.resultID), id != lastSeenResultID {
            lastSeenResultID = id
            if let text = PoC.defaults?.string(forKey: PoC.Key.resultText) {
                textDocumentProxy.insertText(text)
                SharedLog.add("kbd", "テキストを入力: \(text)")
            }
        }
        logView.text = SharedLog.lines.suffix(6).joined(separator: "\n")
    }

    /// キーボード拡張からは UIApplication.open を直接呼べないため、responder chain をたどって呼ぶ。
    /// ⚠️ 公式には認められていない方法。iOS の版によって動かなくなることがある。
    private func openURL(_ url: URL) -> Bool {
        let sel = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let r = responder {
            if r.responds(to: sel), String(describing: type(of: r)).contains("Application") {
                typealias OpenFn = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let fn = unsafeBitCast(r.method(for: sel), to: OpenFn.self)
                fn(r, sel, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = r.next
        }
        return false
    }

    // MARK: - UI

    private func buildUI() {
        guard let root = inputView else { return }
        root.allowsSelfSizing = true

        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.textColor = .secondaryLabel

        micButton.titleLabel?.font = .systemFont(ofSize: 13)
        micButton.setTitleColor(.label, for: .normal)
        micButton.backgroundColor = .secondarySystemFill
        micButton.layer.cornerRadius = 15
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        micButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        micButton.widthAnchor.constraint(equalToConstant: 180).isActive = true

        nextKeyboardButton.setImage(UIImage(systemName: "globe"), for: .normal)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)),
                                     for: .allTouchEvents)

        let deleteButton = UIButton(type: .system)
        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

        let returnButton = UIButton(type: .system)
        returnButton.setTitle("改行", for: .normal)
        returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)

        let bottomRow = UIStackView(arrangedSubviews: [nextKeyboardButton, UIView(), returnButton, deleteButton])
        bottomRow.spacing = 24

        logView.isEditable = false
        logView.isScrollEnabled = false
        logView.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        logView.textColor = .secondaryLabel
        logView.backgroundColor = .clear

        webButton.titleLabel?.font = .boldSystemFont(ofSize: 20)
        webButton.setTitleColor(.systemBackground, for: .normal)
        webButton.layer.cornerRadius = 28
        webButton.addTarget(self, action: #selector(webTapped), for: .touchUpInside)
        webButton.heightAnchor.constraint(equalToConstant: 56).isActive = true
        webButton.widthAnchor.constraint(equalToConstant: 180).isActive = true
        renderWebButton()

        let micRow = UIStackView(arrangedSubviews: [webButton, micButton])
        micRow.axis = .vertical
        micRow.spacing = 8
        micRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [statusLabel, micRow, bottomRow, logView])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
        let height = root.heightAnchor.constraint(equalToConstant: 280)
        height.priority = UILayoutPriority(999)
        height.isActive = true
    }
}
