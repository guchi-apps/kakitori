import AVFoundation
import Speech
import UIKit

/// 音声入力キーボード。
/// 「🎙 話す」でキーボード内の見えない WKWebView を使って録音し、その場で文字起こしして入力する。本体アプリは使わない。
final class KeyboardViewController: UIInputViewController {
    private var refreshTimer: Timer?

    private let statusLabel = UILabel()
    private let logView = UITextView()
    private let nextKeyboardButton = UIButton(type: .system)

    // 録音と文字起こし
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
        // ログの表示を定期的に更新する
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
        if webCapture.isCapturing { webCapture.stop() }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey
    }

    // MARK: - 操作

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
        if !webCapture.isCapturing {
            statusLabel.text = hasFullAccess ? "" : "フルアクセスをオンにしてください"
        }
        logView.text = SharedLog.lines.suffix(6).joined(separator: "\n")
    }

    // MARK: - UI

    private func buildUI() {
        guard let root = inputView else { return }
        root.allowsSelfSizing = true

        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.textColor = .secondaryLabel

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

        let micRow = UIStackView(arrangedSubviews: [webButton])
        micRow.axis = .vertical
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
