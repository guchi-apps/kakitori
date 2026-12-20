import AVFoundation
import Speech
import UIKit

/// 音声入力キーボード。
/// キーボード内の見えない WKWebView を使って録音し、その場で文字起こしして入力する。本体アプリは使わない。
final class KeyboardViewController: UIInputViewController {
    private enum Phase {
        /// 何もしていない
        case idle
        /// マイクを開いている途中。まだ話せない
        case opening
        /// マイクが開いている
        case recording
        /// 録音を止めて、確定した文字起こしを待っている
        case finalizing
    }

    private let keyboardView = KeyboardView()
    private var phase = Phase.idle
    private var talkMode = TalkMode.tap
    /// アイドルのときに帯へ出す案内。nil なら操作方法を出す
    private var notice: String?
    /// 直前に音声入力した文。取り消しの対象
    private var lastInserted: String?
    private var deleteTimer: Timer?
    private var finalizeTimer: Timer?
    private var haptic: UIImpactFeedbackGenerator?

    // 録音と文字起こし
    private let webCapture = WebAudioCapture()
    /// 録音中の文字起こし。コールバックは自分がこれと同じときだけ受け付け、前の録音の結果が混ざらないようにする
    private var transcriber: Transcriber?
    private var partialText = ""
    private var webSamples = 0
    private var webPeakRMS: Float = 0
    private var webStartedAt: Date?
    private let webFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: WebAudioCapture.sampleRate, channels: 1, interleaved: true)!

    // MARK: - ライフサイクル

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        // 録音中は触覚フィードバックが既定で止まるので、許可しておく
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        webCapture.onReady = { [weak self] in
            SharedLog.add("web", "WebView 準備完了")
            self?.render()
        }
        webCapture.onStarted = { [weak self] in self?.webCaptureStarted() }
        webCapture.onAudio = { [weak self] data, rms in self?.appendWebAudio(data, rms: rms) }
        webCapture.onEnded = { [weak self] reason in self?.webCaptureEnded(reason) }
        if let root = inputView { webCapture.attach(to: root) }
    }

    deinit {
        MainActor.assumeIsolated { webCapture.tearDown() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        talkMode = TalkMode.current
        notice = nil
        applyKeyboardAppearance()
        render()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDeleting()
        lastInserted = nil
        if webCapture.isCapturing { webCapture.stop() }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        keyboardView.globeButton.isHidden = !needsInputModeSwitchKey
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        applyKeyboardAppearance()
    }

    // MARK: - 話すボタン

    @objc private func micTouchDown() {
        if talkMode == .hold, phase == .idle { startRecording() }
    }

    @objc private func micTouchUpInside() {
        switch talkMode {
        case .hold:
            micReleased()
        case .tap:
            switch phase {
            case .idle: startRecording()
            case .opening, .recording: webCapture.stop()
            case .finalizing: break
            }
        }
    }

    /// 長押しモードで、ボタンの外で指を離した・タッチが取り消された
    @objc private func micReleased() {
        guard talkMode == .hold, phase == .opening || phase == .recording else { return }
        webCapture.stop()
    }

    // MARK: - 録音

    private func startRecording() {
        guard hasFullAccess else { return finishSession(notice: "フルアクセスをオンにしてください") }
        guard webCapture.isReady else { return finishSession(notice: "準備中です。少し待ってください") }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return finishSession(notice: "音声認識の許可がありません。kakitori アプリで許可してください")
        }
        SharedLog.add("web", "録音開始 mic権限=\(AVAudioApplication.shared.recordPermission == .granted)")

        partialText = ""
        webSamples = 0
        webPeakRMS = 0
        webStartedAt = Date()
        notice = nil

        startTranscriber()

        haptic = UIImpactFeedbackGenerator(style: .medium, view: keyboardView)
        haptic?.prepare()
        phase = .opening
        webCapture.start()
        render()
    }

    /// マイクが実際に開いた。ここで初めて「話してよい」と知らせる
    private func webCaptureStarted() {
        guard phase == .opening, webCapture.isCapturing else { return }
        let ms = Int((Date().timeIntervalSince(webStartedAt ?? Date())) * 1000)
        SharedLog.add("web", "✅ マイク起動成功（\(ms)ms）")
        phase = .recording
        haptic?.impactOccurred()
        render()
    }

    private func appendWebAudio(_ data: Data, rms: Float) {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0 else { return }
        webSamples += Int(frames)
        webPeakRMS = max(webPeakRMS, rms)
        transcriber?.append(data)
    }

    private func webCaptureEnded(_ reason: String) {
        SharedLog.add("web", String(format: "⏹ 終了(%@) %.1f秒 rms最大=%.3f",
                                    reason, Double(webSamples) / WebAudioCapture.sampleRate, webPeakRMS))
        switch phase {
        case .opening:
            // 開ききる前に止めた（長押しが短すぎた）か、開くのに失敗した
            if reason != "stopped" {
                finishSession(notice: "マイクを開けませんでした")
            } else {
                finishSession(notice: talkMode == .hold ? "長押ししたまま話してください" : nil)
            }
        case .recording:
            phase = .finalizing
            transcriber?.finish()
            // 確定結果が返ってこないときは、途中結果を入力して終える
            finalizeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.commit(self.partialText)
                }
            }
            render()
        case .idle, .finalizing:
            break
        }
    }

    // MARK: - 文字起こし

    private func startTranscriber() {
        let transcriber = Transcriber(sourceFormat: webFormat)
        transcriber.onText = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.partialText = text
            self.render()
        }
        transcriber.onFinished = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.commit(text)
        }
        transcriber.onFailed = { [weak self, weak transcriber] error in
            guard let self, self.transcriber === transcriber else { return }
            SharedLog.add("web", "音声認識エラー: \(error)")
            // 途中まで認識できていれば入力する。何も無ければ理由を出して止める
            if self.partialText.isEmpty {
                let notice = (error as? Transcriber.Failure)?.notice ?? "音声認識でエラーが起きました"
                self.finishSession(notice: notice)
            } else {
                self.commit(self.partialText)
            }
        }
        self.transcriber = transcriber
        transcriber.start()
    }

    /// 確定した文を入力欄へ入れて、録音を終える
    private func commit(_ text: String) {
        if text.isEmpty {
            finishSession(notice: "聞き取れませんでした")
        } else {
            // 認識結果は個人的な内容を含むので、ログには文字数だけを残す
            SharedLog.add("web", "📝 認識結果を入力（\(text.count)文字）")
            textDocumentProxy.insertText(text)
            lastInserted = text
            finishSession(notice: "入力しました（\(text.count)文字）")
        }
    }

    private func finishSession(notice: String?) {
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        transcriber?.cancel()
        transcriber = nil
        partialText = ""
        phase = .idle
        self.notice = notice
        // 認識側が先に終わった場合は、録音がまだ続いている
        if webCapture.isCapturing { webCapture.stop() }
        render()
    }

    // MARK: - 取り消しと基本キー

    @objc private func undoTapped() {
        guard let text = lastInserted else { return }
        // カーソルの前が入力した文のままのときだけ消す。長い文では前後関係の一部しか返らないことがある
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let unchanged = before.hasSuffix(text) || (before.count >= min(4, text.count) && text.hasSuffix(before))
        lastInserted = nil
        if unchanged {
            for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
            notice = "取り消しました"
        } else {
            notice = "カーソルの前が変わったため、取り消せません"
        }
        render()
    }

    @objc private func spaceTapped() { type(" ") }
    @objc private func returnTapped() { type("\n") }

    private func type(_ text: String) {
        textDocumentProxy.insertText(text)
        forgetLastInserted()
    }

    /// 押した瞬間に 1 文字消し、押し続けると連続で消す
    @objc private func deleteTouchDown() {
        stopDeleting()
        textDocumentProxy.deleteBackward()
        forgetLastInserted()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.textDocumentProxy.deleteBackward() }
                }
            }
        }
    }

    @objc private func stopDeleting() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    private func forgetLastInserted() {
        guard lastInserted != nil else { return }
        lastInserted = nil
        notice = nil
        render()
    }

    // MARK: - 状態の反映

    private func render() {
        let hold = talkMode == .hold
        switch phase {
        case .idle:
            let guide = hold ? "ボタンを押している間だけ録音します" : "ボタンを押して話すと、ここに文字が出ます"
            keyboardView.showBand(hasFullAccess ? notice ?? guide : "フルアクセスをオンにしてください", style: .hint)
            if webCapture.isReady {
                keyboardView.showMic(hold ? "長押しで話す" : "話す", symbol: "mic.fill", style: .idle)
            } else {
                keyboardView.showMic("準備中", symbol: nil, style: .busy)
            }
        case .opening:
            keyboardView.showBand("マイクを開いています…", style: .hint)
            keyboardView.showMic("準備中", symbol: nil, style: .busy)
        case .recording:
            if partialText.isEmpty {
                keyboardView.showBand("どうぞ、話してください", style: .cue)
                keyboardView.showMic("話してOK", symbol: "circle.fill", style: .recording)
            } else {
                keyboardView.showBand(partialText, style: .transcript)
                keyboardView.showMic(hold ? "離すと確定" : "タップで停止", symbol: "stop.fill", style: .recording)
            }
        case .finalizing:
            keyboardView.showBand(partialText.isEmpty ? "変換中…" : partialText, style: .settled)
            keyboardView.showMic("変換中", symbol: nil, style: .busy)
        }
        keyboardView.undoButton.isEnabled = phase == .idle && lastInserted != nil
    }

    /// 入力欄がダークの外観を求めているときは、端末がライトでも合わせる
    private func applyKeyboardAppearance() {
        overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
    }

    // MARK: - UI

    private func buildUI() {
        guard let root = inputView else { return }
        root.allowsSelfSizing = true

        keyboardView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(keyboardView)
        NSLayoutConstraint.activate([
            keyboardView.topAnchor.constraint(equalTo: root.topAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        let height = root.heightAnchor.constraint(equalToConstant: KeyboardView.height)
        height.priority = UILayoutPriority(999)
        height.isActive = true

        let mic = keyboardView.micButton
        mic.addTarget(self, action: #selector(micTouchDown), for: .touchDown)
        mic.addTarget(self, action: #selector(micTouchUpInside), for: .touchUpInside)
        mic.addTarget(self, action: #selector(micReleased), for: [.touchUpOutside, .touchCancel])

        keyboardView.undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        keyboardView.globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)),
                                           for: .allTouchEvents)
        keyboardView.spaceButton.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)
        keyboardView.returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        keyboardView.deleteButton.addTarget(self, action: #selector(deleteTouchDown), for: .touchDown)
        keyboardView.deleteButton.addTarget(self, action: #selector(stopDeleting),
                                            for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }
}
