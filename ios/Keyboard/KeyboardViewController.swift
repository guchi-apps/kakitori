import AVFoundation
import Speech
import UIKit

/// 音声入力キーボード。声の面のほかに、かな（フリック）・英字・数字の面へ切り替えられる。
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
        /// 認識結果を Claude API で整えている
        case polishing
    }

    /// 文を入れる先。整形を待つ間に別の欄やカーソル位置へ移っていないかを比べる
    private struct InsertionTarget: Equatable {
        let document: UUID
        let before: String?
        let after: String?
    }

    private let keyboardView = KeyboardView()
    private let kanaPad = FlickPadView(kind: .kana)
    private let numberPad = FlickPadView(kind: .number)
    private let alphabetView = AlphabetKeyboardView()
    private let composer = KanaComposer()
    private var composingDocument: UUID?
    /// 入力を始めた時点のカーソルより後ろの文。下線付きの文字はカーソルより前にあるので、入力中は変わらない
    private var composingContextAfter = ""
    /// 最後に使った面。フルアクセスが無くても覚えられるように、拡張の中に保存する
    private static let faceKey = "keyboardFace"
    private var phase = Phase.idle
    private var talkMode = TalkMode.tap
    /// アイドルのときに帯へ出す案内。nil なら操作方法を出す
    private var notice: String?
    /// 直前に音声入力した文。取り消しの対象。フィラーだけで何も入れなかったときは空文字
    private var lastInserted: String?
    /// 整形や単語帳で文が変わったときの認識結果。「認識結果に戻す」の対象
    private var restorableRaw: String?
    /// 直前の入力を残した履歴の ID。「認識結果に戻す」で記録も書き換える
    private var lastHistoryID: UUID?
    /// 直前の入力が試し書きのものか。試し書きの文は履歴にも集計にも残さない
    private var lastIsTest = false
    /// 録音・かなの変換・英字の語を、試し書きで始めたか。記録の時点では画面が閉じていることがあるので、始めた時点で決める
    private var recordingIsTest = false
    private var composingIsTest = false
    private var typedIsTest = false
    /// 整形を待っている文（単語帳で置き換えた後の `text` と、認識結果の `raw`）と、その通信
    private var pending: (text: String, raw: String, isTest: Bool)?
    private var polishTask: Task<Void, Never>?
    private var pendingTarget: InsertionTarget?
    /// この録音が書き込む `DictationDraft` の番号
    private var draftID: UUID?
    /// この録音より前に聞き取って、まだ入力していない認識結果。続きを後ろにつなげる
    private var baseText = ""
    /// ボタンを押さずに録音が終わる（画面から外れた・中断した）。確定した文は入力せずに保持する
    private var keepsResult = false
    /// 画面を出したあと、録音の準備ができたら聞き取りを再開する
    private var wantsResume = false
    private var isOnScreen = false
    /// 英字で打っている途中の語と、その入力欄。区切ったところで単語帳の候補用に数える
    private var typedWord = ""
    private var typedDocument: UUID?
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
            self?.resumeIfNeeded()
        }
        webCapture.onStarted = { [weak self] in self?.webCaptureStarted() }
        webCapture.onAudio = { [weak self] data, rms in self?.appendWebAudio(data, rms: rms) }
        webCapture.onEnded = { [weak self] reason in self?.webCaptureEnded(reason) }
        if let root = inputView { webCapture.attach(to: root) }
    }

    deinit {
        MainActor.assumeIsolated {
            // 文字起こしの Task は自分では終わらない。止めないと認識が裏に残り、数回で同時に動かせる数の上限に達して、
            // 以後の録音がすべて失敗する（#103）
            if let transcriber {
                SharedLog.add("web", "録音・文字起こしの途中でキーボードが破棄されたため中止（phase=\(phase)）")
                transcriber.cancel()
            }
            webCapture.tearDown()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isOnScreen = true
        talkMode = TalkMode.current
        notice = nil
        // 本体アプリの「準備」に、キーボードを追加済み（フルアクセスあり）と出すための印
        if hasFullAccess { KeyboardUsage.lastSeen = Date() }
        applyKeyboardAppearance()
        // 録音中や入れていない文があるときは、声の面を出す
        let saved = UserDefaults.standard.string(forKey: Self.faceKey).flatMap(KeyboardFace.init) ?? .voice
        let holds = heldDraft != nil || DictationDraft.current?.canResume == true
        showFace(phase == .idle && !holds ? saved : .voice)
        render()
        wantsResume = true
        resumeIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 自前の音声入力があると伝えて、iOS がキーボードの下に出す標準のマイクを消す（#114）。
        // 入力欄とつながる前（viewDidLoad など）に設定しても効かないという報告があるので、ここで行う
        hasDictationKey = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDeleting()
        finishComposition()
        countTypedWord()
        isOnScreen = false
        // 整形を待っている間に閉じられたら、認識結果が消えないよう先に入力する
        insertPendingRaw()
        lastInserted = nil
        restorableRaw = nil
        wantsResume = false
        suspendListening()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        for button in [keyboardView.globeButton, kanaPad.globeButton, numberPad.globeButton,
                       alphabetView.globeButton] {
            button.isHidden = !needsInputModeSwitchKey
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        composer.releaseConverter()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        applyKeyboardAppearance()
        checkTypedWordField()
        // 別の入力欄へ移った・アプリが欄を空にした（送信など）ときは、入力中の読みを捨てる
        if !composer.isEmpty,
           composingDocument != textDocumentProxy.documentIdentifier || !textDocumentProxy.hasText {
            composer.clear()
            kanaPad.endToggle()
            renderCandidates()
        }
        discardCompositionIfCursorMoved()
    }

    /// 同じ欄の別の位置へカーソルが移っていたら、読みを持ち越さない（新しい位置に重ねて入るのを防ぐ）。
    /// 後ろの文が同じ位置どうし（行末から別の行末など）の移動は見分けられない
    @discardableResult
    private func discardCompositionIfCursorMoved() -> Bool {
        guard !composer.isEmpty,
              (textDocumentProxy.documentContextAfterInput ?? "") != composingContextAfter else { return false }
        // 移る前の文字が下線付きのまま残っていても、消さずに確定する
        finishComposition()
        return true
    }

    // MARK: - 面の切り替えと手入力

    private func showFace(_ face: KeyboardFace) {
        keyboardView.isHidden = face != .voice
        kanaPad.isHidden = face != .kana
        numberPad.isHidden = face != .number
        alphabetView.isHidden = face != .alphabet
    }

    private func switchFace(_ face: KeyboardFace) {
        // 録音・整形の途中は、状態が見える声の面から動かさない
        guard phase == .idle else { return }
        stopDeleting()
        finishComposition()
        // 数字の面は英字の続きを打つことがあるので、区切りにしない
        if face == .voice || face == .kana { countTypedWord() }
        forgetLastInserted()
        // 声の面では録音と認識がメモリを使うので、変換の辞書を手放す
        if face == .voice { composer.releaseConverter() }
        showFace(face)
        if face != .number { UserDefaults.standard.set(face.rawValue, forKey: Self.faceKey) }
    }

    private func perform(_ action: KeyAction) {
        var action = action
        if discardCompositionIfCursorMoved() {
            switch action {
            // 「次候補」「確定」「小゛゜」のつもりの打鍵で、移った先に空白や改行を入れない
            case .space, .enter, .modify: return
            // 連打の置き換えで、移った先の文字を消さない
            case .kana(let character, _): action = .kana(character, toggled: false)
            default: break
            }
        }
        switch action {
        case .kana(let character, let toggled):
            typeKana(character, toggled: toggled)
        case .text(let text):
            type(text)
        case .deleteDown:
            deleteTouchDown()
        case .deleteUp:
            stopDeleting()
        case .space:
            if composer.isEmpty {
                type(" ")
            } else {
                composer.selectNext()
                showComposition()
            }
        case .enter:
            if composer.isEmpty { type("\n") } else { confirmComposition() }
        case .cursor(let offset):
            // 入力中は読みの中を動かさない（▶ は連打を区切るだけ）
            if composer.isEmpty {
                typedWord = ""
                textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
            }
        case .modify:
            guard let last = composer.reading.last else { return type("^_^") }
            guard composer.selected == nil, let next = KanaModifier.next(of: last) else { return }
            composer.replaceLast(with: next)
            showComposition()
        case .switchFace(let face):
            switchFace(face)
            if face == .voice { startFromMicKey() }
        }
    }

    private func typeKana(_ character: String, toggled: Bool) {
        // 読みが無いときの句読点や括弧は、変換せずにそのまま入れる
        if composer.isEmpty, "、。？！…「」".contains(character) {
            if toggled { textDocumentProxy.deleteBackward() }
            return type(character)
        }
        forgetLastInserted()
        if composer.selected != nil { confirmComposition() }
        composingDocument = textDocumentProxy.documentIdentifier
        if composer.isEmpty {
            composingContextAfter = textDocumentProxy.documentContextAfterInput ?? ""
            composingIsTest = TestTyping.isActive
        }
        if toggled, !composer.isEmpty {
            composer.replaceLast(with: character)
        } else {
            composer.append(character)
        }
        showComposition()
    }

    /// 候補を確定する。読みが余れば、続けて入力中にする
    private func selectCandidate(_ index: Int) {
        guard !discardCompositionIfCursorMoved(), composer.candidates.indices.contains(index) else { return }
        kanaPad.endToggle()
        let text = composer.commit(composer.candidates[index])
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        textDocumentProxy.unmarkText()
        recordTypedWords(text, isTest: composingIsTest)
        if composer.isEmpty { renderCandidates() } else { showComposition() }
    }

    /// 「確定」。候補を選んでいればそれを、いなければ読みのまま入れる
    private func confirmComposition() {
        if let selected = composer.selected { return selectCandidate(selected) }
        finishComposition()
    }

    /// 入力欄に出ている文字列をそのまま確定する
    private func finishComposition() {
        guard !composer.isEmpty else { return }
        textDocumentProxy.unmarkText()
        composer.clear()
        kanaPad.endToggle()
        renderCandidates()
    }

    private func showComposition() {
        let text = composer.display
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        if text.isEmpty { textDocumentProxy.unmarkText() }
        renderCandidates()
    }

    private func renderCandidates() {
        kanaPad.showCandidates(composer.candidates.map(\.text), selected: composer.selected,
                               composing: !composer.isEmpty)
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
            case .finalizing, .polishing: break
            }
        }
    }

    /// 長押しモードで、ボタンの外で指を離した・タッチが取り消された
    @objc private func micReleased() {
        guard talkMode == .hold, phase == .opening || phase == .recording else { return }
        webCapture.stop()
    }

    /// 声以外の面のマイクキーで来たときは、そのまま聞き取りを始める。
    /// まだ入力していない文があるときは、入力・破棄・続きを選べるように声の面で止める
    private func startFromMicKey() {
        guard phase == .idle, talkMode == .tap, webCapture.isReady, heldDraft == nil,
              textDocumentProxy.isSecureTextEntry != true else { return }
        startRecording()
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
        lastInserted = nil
        restorableRaw = nil
        // まだ入力していない文があれば、その続きとして聞き取る
        let previous = DictationDraft.current
        baseText = previous?.raw ?? ""
        // 続きは、話し始めたときの判定を引き継ぐ（#101）
        recordingIsTest = baseText.isEmpty ? TestTyping.isActive : previous?.isTest == true
        let draft = DictationDraft(raw: baseText, isTest: recordingIsTest)
        draft.save()
        draftID = draft.id
        keepsResult = false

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
        if phase == .recording { keyboardView.setLevel(CGFloat(min(1, rms * 8))) }
        transcriber?.append(data)
    }

    private func webCaptureEnded(_ reason: String) {
        SharedLog.add("web", String(format: "⏹ 終了(%@) %.1f秒 rms最大=%.3f",
                                    reason, Double(webSamples) / WebAudioCapture.sampleRate, webPeakRMS))
        switch phase {
        case .opening:
            // 開ききる前に止めた（長押しが短すぎた・続きを話さず入力する）か、開くのに失敗した
            if reason != "stopped" {
                stopListening()
                finishSession(notice: "マイクを開けませんでした")
            } else if talkMode == .tap, !baseText.isEmpty {
                commit("")
            } else {
                stopListening()
                finishSession(notice: talkMode == .hold ? "長押ししたまま話してください" : nil)
            }
        case .recording:
            // "stopped" はボタンで止めたとき。それ以外は中断なので、入力せずに持っておく
            if reason == "stopped" {
                stopListening()
            } else {
                keepsResult = true
            }
            finalizeRecording()
            render()
        case .idle, .finalizing, .polishing:
            break
        }
    }

    /// 音声の終わりを認識へ伝えて、確定した結果を待つ
    private func finalizeRecording() {
        phase = .finalizing
        transcriber?.finish()
        // 確定結果が返ってこないときは、途中結果で終える
        finalizeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.commit(self.partialText)
            }
        }
    }

    /// ボタンで止めた（または再開しても失敗する）ので、開き直しても聞き取りを再開しない
    private func stopListening() {
        DictationDraft.update(draftID) { $0.isListening = false }
    }

    /// 画面から外れるときはマイクを閉じ、聞き取った文を保存する。開き直すと続きから聞き取る
    private func suspendListening() {
        guard phase == .opening || phase == .recording || (phase == .finalizing && keepsResult) else { return }
        SharedLog.add("web", "画面から外れたため聞き取りを保持（phase=\(phase)）")
        keepsResult = true
        // 確定を待たずにプロセスが止まっても残るように、途中結果を先に保存する
        let raw = baseText + partialText
        DictationDraft.update(draftID) {
            $0.raw = raw
            $0.savedAt = Date()
        }
        switch phase {
        case .opening:
            finishSession(notice: nil)
        case .recording:
            finalizeRecording()
            webCapture.stop()
        case .idle, .finalizing, .polishing:
            break
        }
    }

    /// 聞き取り中のまま離れた文があれば、続きの録音を始める
    private func resumeIfNeeded() {
        guard wantsResume, isOnScreen, phase == .idle, webCapture.isReady else { return }
        wantsResume = false
        // 長押しは指が離れた状態で録音できない。パスワードの欄では勝手にマイクを開かない
        guard talkMode == .tap, textDocumentProxy.isSecureTextEntry != true,
              DictationDraft.current?.canResume == true else { return }
        SharedLog.add("web", "聞き取りを再開")
        startRecording()
    }

    // MARK: - 文字起こし

    private func startTranscriber() {
        let transcriber = Transcriber(sourceFormat: webFormat)
        transcriber.onText = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.partialText = text
            let raw = self.baseText + text
            DictationDraft.update(self.draftID) {
                $0.raw = raw
                $0.savedAt = Date()
            }
            self.render()
        }
        transcriber.onFinished = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            // 録音を止める前に認識側が終わったときは、入力せずに持っておく
            if self.phase != .finalizing { self.keepsResult = true }
            self.commit(text)
        }
        transcriber.onFailed = { [weak self, weak transcriber] error in
            guard let self, self.transcriber === transcriber else { return }
            SharedLog.add("web", "音声認識エラー: \(error)")
            if self.phase != .finalizing { self.keepsResult = true }
            // 途中まで認識できていれば使う。何も無ければ理由を出して止める
            if self.partialText.isEmpty {
                // ボタンで止めたあとなら、前に聞き取った文は入力する
                if !self.keepsResult, !self.baseText.isEmpty { return self.commit("") }
                let notice = Transcriber.notice(for: error)
                self.stopListening()
                self.finishSession(notice: notice)
            } else {
                self.commit(self.partialText)
            }
        }
        self.transcriber = transcriber
        transcriber.start()
    }

    /// 確定した認識結果を受け取って録音を終える。ボタンで止めたときは、単語帳で直し、
    /// 設定に応じて整えてから、いまのカーソル位置へ入力する
    private func commit(_ heard: String) {
        let raw = baseText + heard
        if keepsResult {
            DictationDraft.update(draftID) { $0.raw = raw }
            finishSession(notice: raw.isEmpty ? nil : "まだ入力していない文があります")
            // 確定を待つ間に画面へ戻っていたら、ここで再開する
            return resumeIfNeeded()
        }
        guard !raw.isEmpty else {
            DictationDraft.remove()
            return finishSession(notice: "聞き取れませんでした")
        }
        DictationDraft.update(draftID) {
            $0.raw = raw
            $0.isListening = false
        }
        // 画面から外れている間は入れない。開き直して「ここに入力」で入れる
        guard isOnScreen else { return finishSession(notice: "まだ入力していない文があります") }
        let words = WordDictionary.words
        let text = WordDictionary.apply(raw, words: words)
        guard PolishSetting.isEnabled else {
            return insert(text, raw: raw, isTest: recordingIsTest, notice: "入力しました（\(text.count)文字）")
        }
        guard let apiKey = APIKeyStore.read() else {
            return insert(text, raw: raw, isTest: recordingIsTest, notice: "APIキーが未設定のため、そのまま入力しました")
        }
        polish(text, raw: raw, words: words, apiKey: apiKey)
    }

    private func polish(_ text: String, raw: String, words: [DictionaryWord], apiKey: String) {
        pending = (text, raw, recordingIsTest)
        let isTest = recordingIsTest
        pendingTarget = currentTarget()
        endCapture(next: .polishing)
        render()

        let startedAt = Date()
        polishTask = Task { @MainActor [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await TextPolisher.polish(text, words: words, apiKey: apiKey))
            } catch {
                result = .failure(error)
            }
            // 取り消された通信の結果は捨てる（認識結果は入力済み）
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.polishTask = nil
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            switch result {
            case .success(let polished):
                // 本文は個人的な内容を含むので、ログには文字数だけを残す
                SharedLog.add("polish", "✅ 整形（\(ms)ms、\(text.count)→\(polished.count)文字）")
                let notice = polished.isEmpty ? "フィラーだけだったので入力しませんでした"
                    : polished == text ? "入力しました（\(text.count)文字）"
                    : "整えて入力しました（\(polished.count)文字）"
                self.deliver(polished, raw: raw, isTest: isTest, notice: notice)
            case .failure(let error):
                let failure = error as? TextPolisher.Failure
                SharedLog.add("polish", "整形失敗（\(ms)ms）: \(failure.map { "\($0)" } ?? "unknown")")
                self.deliver(text, raw: raw, isTest: isTest, notice: "\(failure?.notice ?? "整形できなかったため")、そのまま入力しました")
            }
        }
    }

    /// 整形を待たずに、整える前の文を入力する
    private func insertPendingRaw() {
        guard let (text, raw, isTest) = pending else { return }
        polishTask?.cancel()
        polishTask = nil
        pending = nil
        SharedLog.add("polish", "整形を中断")
        deliver(text, raw: raw, isTest: isTest, notice: "整形をやめて、そのまま入力しました")
    }

    /// 整形を待った文を入れる。待つ間に入力先が変わっていたら、別の場所へ入れずに持っておく
    private func deliver(_ text: String, raw: String, isTest: Bool, notice: String) {
        guard !text.isEmpty, currentTarget() != pendingTarget else {
            return insert(text, raw: raw, isTest: isTest, notice: notice)
        }
        SharedLog.add("polish", "入力先が変わったため保留")
        DictationDraft.update(draftID) {
            $0.text = text
            $0.savedAt = Date()
        }
        lastInserted = nil
        restorableRaw = nil
        finishSession(notice: "入力先が変わったため、まだ入力していません")
    }

    private func currentTarget() -> InsertionTarget {
        InsertionTarget(document: textDocumentProxy.documentIdentifier,
                        before: textDocumentProxy.documentContextBeforeInput,
                        after: textDocumentProxy.documentContextAfterInput)
    }

    /// 入力欄へ入れて、アイドルに戻る。`text` が `raw` と違えば「認識結果に戻す」を出す
    private func insert(_ text: String, raw: String, isTest: Bool, notice: String) {
        SharedLog.add("web", "📝 入力（\(text.count)文字）")
        if !text.isEmpty { textDocumentProxy.insertText(text) }
        // 本体アプリの履歴とホームの集計に使う。取り消しても後から拾えるよう、ここで残す
        lastHistoryID = isTest ? nil : InputHistory.record(text: text, raw: raw)
        lastIsTest = isTest
        DictationDraft.remove()
        lastInserted = text
        restorableRaw = text == raw ? nil : raw
        finishSession(notice: notice)
    }

    /// 録音と文字起こしを片付けて、次の段階へ進む
    private func endCapture(next: Phase) {
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        transcriber?.cancel()
        transcriber = nil
        partialText = ""
        baseText = ""
        phase = next
        // 認識側が先に終わった場合は、録音がまだ続いている
        if webCapture.isCapturing { webCapture.stop() }
    }

    private func finishSession(notice: String?) {
        self.notice = notice
        endCapture(next: .idle)
        render()
    }

    // MARK: - 取り消しと基本キー

    /// 帯の右のボタン。まだ入力していない文があれば「破棄」、なければ「取り消し」
    @objc private func undoTapped() {
        if heldDraft != nil {
            DictationDraft.remove()
            notice = "破棄しました"
            return render()
        }
        guard let text = lastInserted, !text.isEmpty else { return }
        let unchanged = isBeforeCursor(text)
        lastInserted = nil
        restorableRaw = nil
        if unchanged {
            for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
            notice = "取り消しました"
        } else {
            notice = "カーソルの前が変わったため、取り消せません"
        }
        render()
    }

    /// まだ入力していない文
    private var heldDraft: DictationDraft? {
        guard let draft = DictationDraft.current, !draft.raw.isEmpty else { return nil }
        return draft
    }

    /// 帯のボタン。保留中の文があれば「ここに入力」、なければ「認識結果に戻す」
    @objc private func restoreTapped() {
        if let draft = heldDraft {
            if let text = draft.text {
                return insert(text, raw: draft.raw, isTest: draft.isTest, notice: "入力しました（\(text.count)文字）")
            }
            draftID = draft.id
            baseText = draft.raw
            keepsResult = false
            recordingIsTest = draft.isTest
            return commit("")
        }
        guard let raw = restorableRaw, let text = lastInserted else { return }
        restorableRaw = nil
        if text.isEmpty || isBeforeCursor(text) {
            for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(raw)
            // フィラーだけとして何も入れなかった文は記録していないので、ここで初めて記録する
            if lastIsTest {
                // 試し書きの文は記録していないので、書き換えるものも無い
            } else if text.isEmpty {
                lastHistoryID = InputHistory.record(text: raw, raw: raw)
            } else {
                InputHistory.revertToRaw(lastHistoryID, from: text, to: raw)
            }
            lastInserted = raw
            notice = "認識結果に戻しました"
        } else {
            lastInserted = nil
            notice = "カーソルの前が変わったため、戻せません"
        }
        render()
    }

    /// カーソルの前が入力した文のままか。長い文では前後関係の一部しか返らないことがある
    private func isBeforeCursor(_ text: String) -> Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        return before.hasSuffix(text) || (before.count >= min(4, text.count) && text.hasSuffix(before))
    }

    @objc private func spaceTapped() { type(" ") }
    @objc private func returnTapped() { type("\n") }

    private func type(_ text: String) {
        insertPendingRaw()
        let continuesWord = text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+#.-".contains($0)) }
        // 改行で送信されると欄が空になるので、入れる前に数える
        if !continuesWord { countTypedWord() }
        textDocumentProxy.insertText(text)
        if continuesWord {
            if typedWord.isEmpty { typedIsTest = TestTyping.isActive }
            typedWord += text
            typedDocument = textDocumentProxy.documentIdentifier
        }
        forgetLastInserted()
    }

    // MARK: - 打った語を数える

    /// 入力欄の移動と、アプリ側で欄が空になったことを反映する
    private func checkTypedWordField() {
        guard !typedWord.isEmpty else { return }
        if typedDocument != textDocumentProxy.documentIdentifier {
            typedWord = ""
        } else if !textDocumentProxy.hasText {
            // アプリの送信ボタンで欄が空になったときは、そこまでを 1 語にする
            countTypedWord(fieldCleared: true)
        }
    }

    /// 打ち終えた英字の語を数える。`fieldCleared` でなければ、カーソルの前が打ったとおりのときだけ数える
    private func countTypedWord(fieldCleared: Bool = false) {
        let word = typedWord
        typedWord = ""
        guard !word.isEmpty else { return }
        if !fieldCleared {
            guard let before = textDocumentProxy.documentContextBeforeInput, before.hasSuffix(word) else { return }
            // 元からあった語の後ろに書き足したときは、途中の切れ端なので数えない
            if let previous = before.dropLast(word.count).last,
               previous.isASCII, previous.isLetter || previous.isNumber { return }
        }
        recordTypedWords(word, isTest: typedIsTest)
    }

    /// パスワード・メールアドレス・URL の欄と、試し書きで打った語は残さない
    private func recordTypedWords(_ text: String, isTest: Bool) {
        let keyboardType = textDocumentProxy.keyboardType ?? .default
        guard !isTest, hasFullAccess, textDocumentProxy.isSecureTextEntry != true,
              keyboardType != .emailAddress, keyboardType != .URL else { return }
        TypedWords.record(text)
    }

    /// 押した瞬間に 1 文字消し、押し続けると連続で消す
    @objc private func deleteTouchDown() {
        stopDeleting()
        insertPendingRaw()
        deleteOnce()
        forgetLastInserted()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.deleteOnce() }
                }
            }
        }
    }

    private func deleteOnce() {
        guard !composer.isEmpty else {
            if !typedWord.isEmpty { typedWord.removeLast() }
            return textDocumentProxy.deleteBackward()
        }
        composer.deleteLast()
        showComposition()
    }

    @objc private func stopDeleting() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    private func forgetLastInserted() {
        guard lastInserted != nil else { return }
        lastInserted = nil
        restorableRaw = nil
        notice = nil
        render()
    }

    // MARK: - 状態の反映

    private func render() {
        let hold = talkMode == .hold
        switch phase {
        case .idle:
            let draft = heldDraft
            let guide = hold ? "ボタンを押している間だけ録音します" : "ボタンを押して話すと、ここに文字が出ます"
            if !hasFullAccess {
                keyboardView.showBand("フルアクセスをオンにしてください", style: .hint)
            } else if let notice {
                keyboardView.showBand(notice, style: .hint)
            } else if let draft {
                keyboardView.showBand(draft.text ?? draft.raw, style: .settled)
            } else {
                keyboardView.showBand(guide, style: .hint)
            }
            if webCapture.isReady {
                let title = hold ? "長押しで話す" : draft == nil ? "話す" : "続きを話す"
                keyboardView.showMic(title, symbol: "mic.fill", style: .idle)
            } else {
                keyboardView.showMic("準備中", symbol: nil, style: .busy)
            }
        case .opening:
            keyboardView.showBand("マイクを開いています…", style: .hint)
            keyboardView.showMic("準備中", symbol: nil, style: .busy)
        case .recording:
            let heard = baseText + partialText
            if heard.isEmpty {
                keyboardView.showBand("どうぞ、話してください", style: .cue)
                keyboardView.showMic("", symbol: "circle.fill", style: .recording)
                keyboardView.micButton.accessibilityLabel = "話してOK"
            } else {
                keyboardView.showBand(heard, style: .transcript)
                keyboardView.showMic(hold ? "離すと確定" : "タップで停止", symbol: "stop.fill", style: .recording)
            }
        case .finalizing:
            let heard = baseText + partialText
            keyboardView.showBand(heard.isEmpty ? "変換中…" : heard, style: .settled)
            keyboardView.showMic("変換中", symbol: nil, style: .busy)
        case .polishing:
            keyboardView.showBand(pending?.text ?? "", style: .settled)
            keyboardView.showMic("整形中", symbol: nil, style: .busy)
        }
        keyboardView.kanaButton.isEnabled = phase == .idle
        keyboardView.alphabetButton.isEnabled = phase == .idle
        let holding = phase == .idle && heldDraft != nil
        keyboardView.undoButton.configuration?.title = holding ? "破棄" : "取り消し"
        keyboardView.undoButton.configuration?.image = UIImage(systemName: holding ? "trash" : "arrow.uturn.backward")
        keyboardView.undoButton.isEnabled = holding || (phase == .idle && lastInserted?.isEmpty == false)
        keyboardView.restoreButton.configuration?.title = holding ? "ここに入力" : "認識結果に戻す"
        keyboardView.restoreButton.isHidden = phase != .idle || (!holding && restorableRaw == nil)
    }

    /// 入力欄がダークの外観を求めているときは、端末がライトでも合わせる
    private func applyKeyboardAppearance() {
        overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
    }

    // MARK: - UI

    private func buildUI() {
        guard let root = inputView else { return }
        root.allowsSelfSizing = true

        for view in [keyboardView, kanaPad, numberPad, alphabetView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: root.topAnchor),
                view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        showFace(.voice)
        let height = root.heightAnchor.constraint(equalToConstant: KeyboardView.height)
        height.priority = UILayoutPriority(999)
        height.isActive = true

        let mic = keyboardView.micButton
        mic.addTarget(self, action: #selector(micTouchDown), for: .touchDown)
        mic.addTarget(self, action: #selector(micTouchUpInside), for: .touchUpInside)
        mic.addTarget(self, action: #selector(micReleased), for: [.touchUpOutside, .touchCancel])

        keyboardView.undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        keyboardView.restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        for button in [keyboardView.globeButton, kanaPad.globeButton, numberPad.globeButton,
                       alphabetView.globeButton] {
            button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        kanaPad.onAction = { [weak self] in self?.perform($0) }
        numberPad.onAction = { [weak self] in self?.perform($0) }
        alphabetView.onAction = { [weak self] in self?.perform($0) }
        kanaPad.onSelectCandidate = { [weak self] in self?.selectCandidate($0) }
        keyboardView.kanaButton.addAction(UIAction { [weak self] _ in self?.switchFace(.kana) },
                                          for: .touchUpInside)
        keyboardView.alphabetButton.addAction(UIAction { [weak self] _ in self?.switchFace(.alphabet) },
                                              for: .touchUpInside)
        keyboardView.spaceButton.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)
        keyboardView.returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        keyboardView.deleteButton.addTarget(self, action: #selector(deleteTouchDown), for: .touchDown)
        keyboardView.deleteButton.addTarget(self, action: #selector(stopDeleting),
                                            for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }
}
