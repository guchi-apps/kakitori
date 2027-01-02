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
        /// 認識結果を AI で整えている
        case polishing
        /// 選んだ文への指示の結果（答え・直した文）を出して、押されるのを待っている
        case reviewing
    }

    /// 文を入れる先。整形を待つ間に別の欄やカーソル位置へ移っていないかを比べる
    private struct InsertionTarget: Equatable {
        let document: UUID
        let before: String?
        let after: String?
    }

    /// 選んだ文に声で指示している途中（#198・#232）。指示の録音を始めてから、置き換えるか閉じるまで
    private struct Edit {
        let id = UUID()
        /// `selectedText` が返した文。長い選択では一部だけなので、選択が変わっていないかの確認にだけ使う（#287）
        let selected: String
        /// 選んだ文の全体。AI へ送り、「元に戻す」で戻す
        let original: String
        let target: InsertionTarget
        let isTest: Bool
        /// 聞き取った指示。nil の間は録音中
        var instruction: String?
        /// 返ってきた結果。直した文は「置き換える」を押すまで入力欄に入れない
        var reply: TextPolisher.Reply?
    }

    private let keyboardView = KeyboardView()
    /// 入力ビューの高さ。指示の結果を出す間だけ広げる
    private var heightConstraint: NSLayoutConstraint?
    private let kanaPad = FlickPadView(kind: .kana)
    private let numberPad = FlickPadView(kind: .number)
    private let alphabetView = AlphabetKeyboardView(kind: .letters)
    private let alphabetNumberView = AlphabetKeyboardView(kind: .number)
    private let composer = KanaComposer()
    private var composingDocument: UUID?
    /// 入力を始めた時点のカーソルより後ろの文。下線付きの文字はカーソルより前にあるので、入力中は変わらない
    private var composingContextAfter = ""
    /// 最後に使った面。フルアクセスが無くても覚えられるように、拡張の中に保存する
    private static let faceKey = "keyboardFace"
    private let session = DictationSession.shared
    /// 録音中の文を整えておき、帯に出す
    private let live = LivePolisher()
    /// 録音は画面をまたいで `DictationSession` が持つ。整形はこの画面の仕事
    private var phase: Phase {
        if edit?.reply != nil { return .reviewing }
        if pending != nil || edit?.instruction != nil { return .polishing }
        switch session.phase {
        case .idle: return .idle
        case .opening: return .opening
        case .recording: return .recording
        case .finalizing: return .finalizing
        }
    }
    private var talkMode = TalkMode.tap
    /// アイドルのときに帯へ出す案内。nil なら操作方法を出す
    private var notice: String?
    /// 直前に音声入力した文。取り消しの対象。フィラーだけで何も入れなかったときは空文字
    private var lastInserted: String? {
        didSet { replaced = nil }
    }
    /// `lastInserted` が声の指示で置き換えた文のとき、直す前の文と、そのときのカーソルの前後。「元に戻す」に使う
    private var replaced: (original: String, target: InsertionTarget)?
    /// 入力欄で選んでいる文。声で指示できない欄や設定では nil
    private var selection: String? {
        didSet {
            if selection != nil, selection != oldValue { copyBaseline = UIPasteboard.general.changeCount }
        }
    }
    /// 選んでいる文を最初に見た時点のクリップボードの更新回数。これより後のコピーだけを全文として使う（#287）
    private var copyBaseline = 0
    /// 読み取ったクリップボード。長押しで押し直したときに、貼り付けの確認をもう一度出さないために持つ
    private var copiedCache: (changeCount: Int, text: String)?
    private var edit: Edit?
    /// 整形や単語帳で文が変わったときの認識結果。「認識結果に戻す」の対象
    private var restorableRaw: String?
    /// 直前に入力した文の認識結果と、整えたモード。別のモードで入れ直すのに使う（`lastInserted` があるときだけ有効）
    private var lastRaw = ""
    private var lastMode = PolishMode.talk
    /// 直前の文を入れたときの、カーソルより後ろの文
    private var lastContextAfter = ""
    private var polishMode = PolishMode.saved
    /// 整形がオンで、選んだ AI の準備もできている。どちらかが無ければモードを出さない
    private var canPolish = false
    /// 直前の入力を残した履歴の ID。「認識結果に戻す」で記録も書き換える
    private var lastHistoryID: UUID?
    /// 直前の入力が試し書きのものか。試し書きの文は履歴にも集計にも残さない
    private var lastIsTest = false
    /// 「コピー」の対象。`lastInserted` と違い、打鍵や画面の開き直しでは忘れない（#168）
    private var copyable: LastInput?
    /// いまの `copyable`（保留中の文があればそちら）をコピー済みか
    private var didCopy = false
    /// かなの変換・英字の語を、試し書きで始めたか。記録の時点では画面が閉じていることがあるので、始めた時点で決める
    private var composingIsTest = false
    private var typedIsTest = false
    /// 整形を待っている文（単語帳で置き換えた後の `text` と、認識結果の `raw`）と、その通信。
    /// 別のモードで入れ直すときは、入力欄にある文が `replacing` に入る
    private var pending: (text: String, raw: String, isTest: Bool, replacing: String?)?
    private var polishTask: Task<Void, Never>?
    private var pendingTarget: InsertionTarget?
    /// 入力しようとしている文が入っている `DictationDraft` の番号
    private var draftID: UUID?
    /// 画面を出したあと、録音の準備ができたら聞き取りを再開する
    private var wantsResume = false
    private var isOnScreen = false
    private var appearedAt = Date()
    /// 英字の面などで打っている途中の、空白までのひとかたまりと、その入力欄。区切ったところで単語帳の候補用に数える
    private var typedWord = ""
    private var typedDocument: UUID?
    /// 英字の面の予測（#357）。自分の語は面を出すときに読み直す
    private let predictor = EnglishPredictor()
    private var ownWords = EnglishPredictor.OwnWords()
    private var predictionTask: Task<Void, Never>?
    /// 予測を出している（調べている）打ちかけの語。nil は帯を必ず描き直す
    private var predictedWord: String?
    /// 削除と ◀▶ の長押しの繰り返し
    private var repeatTimer: Timer?
    /// 「すべて削除」の続き。前の文が無くなるまで繰り返す
    private var deleteAllTimer: Timer?
    /// 削除キーを押したとき、かなを入力中だったか。そのまま滑らせても、入力済みの行は消さない
    private var deleteBeganComposing = false
    private var deleteRepeated = false
    private var haptic: UIImpactFeedbackGenerator?

    // MARK: - ライフサイクル

    override func loadView() {
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        live.onChange = { [weak self] in self?.render() }
        live.canSend = { [weak self] in self?.canSendLive == true }
        // 録音中は触覚フィードバックが既定で止まるので、許可しておく
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
    }

    deinit {
        MainActor.assumeIsolated {
            // 画面が外れた通知なしに破棄されても、画面外の時間制限が始まるようにする
            session.release(self)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isOnScreen = true
        appearedAt = Date()
        session.claim(self, hostView: inputView)
        talkMode = TalkMode.current
        composer.isLive = LiveConversionSetting.isEnabled
        composer.neuralModel = NeuralKanaModel.current
        notice = nil
        updateCanPolish()
        session.syncAppRecording()
        archiveHeldDraft()
        copyable = LastInput.load()
        didCopy = false
        // 本体アプリの「準備」に、キーボードを追加済み（フルアクセスあり）と出すための印
        if hasFullAccess { KeyboardUsage.lastSeen = Date() }
        applyKeyboardAppearance()
        selection = readSelection()
        // 画面が出る前のコピーは、同じ選択に見えても別の文のものかもしれないので使わない
        if selection != nil { copyBaseline = UIPasteboard.general.changeCount }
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
        stopRepeating()
        stopDeletingAll()
        finishComposition()
        countTypedWord()
        isOnScreen = false
        // 整形を待っている間に閉じられたら、認識結果が消えないよう先に入力する
        insertPendingRaw()
        live.reset()
        lastInserted = nil
        restorableRaw = nil
        // 試し書きの文はファイルに置いていないので、画面を閉じたら忘れる
        copyable = nil
        wantsResume = false
        // 指示の録音は `release` で取りやめる。結果の待ちや確認の途中でも、文は変えない
        defer { edit = nil }
        // 録音は止めない。別のアプリや入力欄へ移っても続け、次に出た画面が引き継ぐ
        session.release(self)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        for button in [keyboardView.globeButton, kanaPad.globeButton, numberPad.globeButton,
                       alphabetView.globeButton,
                       alphabetNumberView.globeButton] {
            button.isHidden = !needsInputModeSwitchKey
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        composer.handleMemoryWarning()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        applyKeyboardAppearance()
        checkTypedWordField()
        // 別の入力欄へ移った・アプリが欄を空にした（送信など）ときは、入力中の読みを捨てる
        if !composer.isEmpty,
           composingDocument != textDocumentProxy.documentIdentifier || !textDocumentProxy.hasText {
            composer.clear()
            renderCandidates()
        }
        discardCompositionIfCursorMoved()
        updateSelection()
        updatePredictions()
    }

    /// 選択だけが変わったときは、アプリによってこちらと `textDidChange` のどちらが呼ばれるか分からない
    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        updateSelection()
        updatePredictions()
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
        if face == .alphabetNumber, alphabetNumberView.isHidden { alphabetNumberView.showFirstPage() }
        alphabetNumberView.isHidden = face != .alphabetNumber
        // 開いたままの登録の一覧は持ち越さない（本体アプリで直した内容が反映されないため）
        kanaPad.closeRecall()
        if face == .alphabet {
            ownWords = .load()
            // 辞書の読み込みは時間がかかることがあるので、面を出した後、打ち始める前に済ませておく
            Task { [predictor] in _ = predictor.predictions(for: "th", own: .init()) }
            predictedWord = nil
            updatePredictions()
        }
    }

    /// パスワード・確認コードの欄。「パスワードを表示」にすると `isSecureTextEntry` は外れるので、欄の種類も見る
    private var isPasswordField: Bool {
        if textDocumentProxy.isSecureTextEntry == true { return true }
        guard let type = textDocumentProxy.textContentType ?? nil else { return false }
        return [.password, .newPassword, .oneTimeCode].contains(type)
    }

    /// 後片付け（入力中の文字の確定など）は `viewWillDisappear` がする
    @objc private func hideTapped() {
        dismissKeyboard()
    }

    // MARK: - 英語の予測

    /// 打ちかけの英単語。文を選んでいる間と、パスワード・メール・URL の欄では nil
    private func partialEnglishWord() -> String? {
        let proxy = textDocumentProxy
        let keyboardType = proxy.keyboardType ?? .default
        guard !isPasswordField, keyboardType != .emailAddress, keyboardType != .URL,
              proxy.selectedText?.isEmpty != false else { return nil }
        return EnglishPredictor.partialWord(before: proxy.documentContextBeforeInput ?? "",
                                            after: proxy.documentContextAfterInput ?? "")
    }

    private func updatePredictions() {
        guard !alphabetView.isHidden else { return }
        let word = partialEnglishWord() ?? ""
        guard word != predictedWord else { return }
        predictedWord = word
        predictionTask?.cancel()
        guard !word.isEmpty else { return alphabetView.showPredictions([], typed: "") }
        // 打鍵の反映を待たせないように、少し手が止まってから調べる。続けて打てば取り消す
        predictionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            alphabetView.showPredictions(predictor.predictions(for: word, own: ownWords), typed: word)
        }
    }

    /// 打ちかけの語を予測に置き換えて、空白を足す
    private func selectPrediction(_ prediction: String, typed: String) {
        stopDeletingAll()
        cancelEdit()
        insertPendingRaw()
        // 帯を作った後に文やカーソルが変わっていたら、何もしない
        guard partialEnglishWord() == typed else { return updatePredictions() }
        let isTest = typedWord.isEmpty ? TestTyping.isActive : typedIsTest
        // 打ちかけの語の前に記号などが続いていれば、まとめて判定する
        let head = typedWord.hasSuffix(typed) ? typedWord.dropLast(typed.count) : ""
        typedWord = ""
        for _ in 0..<typed.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(prediction + " ")
        recordTypedWords(head + prediction, isTest: isTest)
        forgetLastInserted()
        updatePredictions()
    }

    private func switchFace(_ face: KeyboardFace) {
        guard canSwitchFace else { return }
        stopDeletingAll()
        // 出ている指示の結果は閉じる
        if phase == .reviewing { cancelEdit() }
        // まだ何も聞き取れていない録音は、取りやめて切り替える（#189）
        session.cancel()
        stopRepeating()
        finishComposition()
        // 数字の面は英字の続きを打つことがあるので、区切りにしない
        if face == .voice || face == .kana { countTypedWord() }
        forgetLastInserted()
        // 声の面では録音と認識がメモリを使うので、変換の辞書を手放す
        if face == .voice { composer.releaseConverter() }
        showFace(face)
        if ![.number, .alphabetNumber].contains(face) { UserDefaults.standard.set(face.rawValue, forKey: Self.faceKey) }
    }

    /// 聞き取った文がある録音や整形の途中は、状態が見える声の面から動かさない
    private var canSwitchFace: Bool {
        switch phase {
        case .idle, .reviewing: return true
        case .opening, .recording: return session.heard.isEmpty
        case .finalizing, .polishing: return false
        }
    }

    private func perform(_ action: KeyAction) {
        stopDeletingAll()
        if discardCompositionIfCursorMoved() {
            switch action {
            // 「次候補」「確定」「小゛゜」のつもりの打鍵で、移った先に空白や改行を入れない
            case .space, .fullWidthSpace, .enter, .modify: return
            default: break
            }
        }
        switch action {
        case .kana(let character):
            typeKana(character)
        case .text(let text):
            type(text)
        case .deleteDown:
            deleteTouchDown()
        case .deleteTap:
            // 長押しで消した後に離したときは、もう消さない
            if !deleteRepeated { deleteByKey() }
        case .deleteUp, .cursorUp:
            stopRepeating()
        case .deleteAll:
            deleteAll()
        case .deleteLine:
            deleteLine()
        case .space, .fullWidthSpace:
            if composer.isEmpty {
                if case .fullWidthSpace = action { type("\u{3000}") } else { type(" ") }
            } else {
                composer.selectNext()
                showComposition()
            }
        case .enter:
            if composer.isEmpty { type("\n") } else { confirmComposition() }
        case .cursorDown(let offset):
            moveCursor(offset)
            startRepeating { $0.moveCursor(offset) }
        case .modify:
            guard let last = composer.reading.last else { return }
            guard composer.selected == nil, let next = KanaModifier.next(of: last) else { return }
            composer.replaceLast(with: next)
            showComposition()
        case .recall(let text):
            // 登録した文字（メールアドレスなど）は、打った語の候補に数えない
            type(text, countsWord: false)
        case .switchFace(let face):
            switchFace(face)
            if face == .voice { startFromMicKey() }
        case .editSelection:
            switchFace(.voice)
            if talkMode == .tap { startEditing() }
        }
        updatePredictions()
    }

    private func typeKana(_ character: String) {
        // 句読点や括弧も、標準のキーボードと同じく入力中にして「確定」で決める。すぐ入れると、確定のつもりの打鍵が改行になる（#205）
        forgetLastInserted()
        if composer.selected != nil { confirmComposition() }
        composingDocument = textDocumentProxy.documentIdentifier
        if composer.isEmpty {
            composingContextAfter = textDocumentProxy.documentContextAfterInput ?? ""
            composingIsTest = TestTyping.isActive
            composer.setContext(isPasswordField
                                ? nil : textDocumentProxy.documentContextBeforeInput ?? "")
        }
        if let committed = composer.append(character) { insertCommitted(committed) }
        showComposition()
    }

    /// 下線付きの文字列を、確定した文字で置き換える。setMarkedText → unmarkText で確定すると、
    /// すぐ後に続きの読みを setMarkedText したとき、確定した文字まで置き換わって消える（#122）
    private func insertCommitted(_ text: String, record: Bool = true) {
        textDocumentProxy.insertText(text)
        if record { recordTypedWords(text, isTest: composingIsTest) }
    }

    /// 候補を確定する。読みが余れば、続けて入力中にする
    private func selectCandidate(_ index: Int) {
        stopDeletingAll()
        guard !discardCompositionIfCursorMoved(), composer.candidates.indices.contains(index) else { return }
        let candidate = composer.candidates[index]
        // 単語帳に登録した文字（メールアドレスなど）は、打った語の候補に数えない
        insertCommitted(composer.commit(candidate), record: candidate.converted != nil || candidate.isCorrection)
        if composer.isEmpty { renderCandidates() } else { showComposition() }
    }

    /// 「確定」。候補を選んでいればそれを、いなければ下線に出ているまま（ライブ変換の表記か読み）を入れる
    private func confirmComposition() {
        if let selected = composer.selected { return selectCandidate(selected) }
        if let live = composer.liveCandidate {
            insertCommitted(composer.commit(live))
            return renderCandidates()
        }
        finishComposition()
    }

    /// 入力欄に出ている文字列をそのまま確定する
    private func finishComposition() {
        guard !composer.isEmpty else { return }
        textDocumentProxy.unmarkText()
        composer.clear()
        renderCandidates()
    }

    private func showComposition() {
        let text = composer.display
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        if text.isEmpty { textDocumentProxy.unmarkText() }
        renderCandidates()
    }

    private func renderCandidates(keepingPosition: Bool = false) {
        kanaPad.showCandidates(composer.candidates.map(\.text), selected: composer.selected,
                               reading: composer.reading, keepingPosition: keepingPosition)
    }

    // MARK: - 話すボタン

    @objc private func micTouchDown() {
        session.claim(self, hostView: inputView)
        if talkMode == .hold, phase == .idle { startRecording() }
    }

    @objc private func micTouchUpInside() {
        stopDeletingAll()
        session.claim(self, hostView: inputView)
        switch talkMode {
        case .hold:
            micReleased()
        case .tap:
            switch phase {
            case .idle: startRecording()
            case .opening, .recording: session.stop()
            case .finalizing, .polishing, .reviewing: break
            }
        }
    }

    @objc private func editTouchDown() {
        session.claim(self, hostView: inputView)
        if talkMode == .hold { startEditing() }
    }

    @objc private func editTouchUpInside() {
        stopDeletingAll()
        session.claim(self, hostView: inputView)
        guard talkMode == .tap else { return micReleased() }
        switch phase {
        case .idle: startEditing()
        case .opening, .recording: session.stop()
        case .finalizing, .polishing, .reviewing: break
        }
    }

    /// 長押しモードで、ボタンの外で指を離した・タッチが取り消された
    @objc private func micReleased() {
        guard talkMode == .hold, phase == .opening || phase == .recording else { return }
        session.stop()
    }

    /// 声以外の面のマイクキーで来たときは、そのまま聞き取りを始める。
    /// まだ入力していない文があるときは、入力・破棄・続きを選べるように声の面で止める
    private func startFromMicKey() {
        guard phase == .idle, talkMode == .tap, session.isReady, heldDraft == nil,
              !isPasswordField else { return }
        startRecording()
    }

    // MARK: - 録音

    /// `editing` があれば、入力する文ではなく、選んだ文への指示を聞き取る
    private func startRecording(editing: Edit? = nil) {
        stopDeletingAll()
        guard hasFullAccess else { return finishSession(notice: "フルアクセスをオンにしてください") }
        guard session.isReady else { return finishSession(notice: "準備中です。少し待ってください") }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return finishSession(notice: "音声認識の許可がありません。kakitori アプリで許可してください")
        }
        notice = nil
        lastInserted = nil
        restorableRaw = nil
        didCopy = false
        haptic = UIImpactFeedbackGenerator(style: .medium, view: keyboardView)
        haptic?.prepare()
        live.reset()
        // 話している間にログインの更新を済ませ、話し終えた後に待たせない
        if canPolish, case .chatGPT = AIAccess.current { Task { try? await ChatGPTAccount.accessToken() } }
        edit = editing
        session.start(isInstruction: editing != nil)
    }

    /// 聞き取り中のまま止まった文があれば、続きの録音を始める
    private func resumeIfNeeded() {
        guard wantsResume, isOnScreen, phase == .idle, session.isReady else { return }
        wantsResume = false
        // 長押しは指が離れた状態で録音できない。パスワードの欄では勝手にマイクを開かない
        guard talkMode == .tap, !isPasswordField,
              DictationDraft.current?.canResume == true else { return }
        SharedLog.add("web", "聞き取りを再開")
        startRecording()
    }

    // MARK: - 入力

    /// 認識結果を単語帳で直し、設定に応じて整えてから、いまのカーソル位置へ入力する
    private func enter(_ raw: String, isTest: Bool) {
        stopDeletingAll()
        let text = WordDictionary.apply(raw, words: WordDictionary.words)
        guard PolishSetting.isEnabled else {
            return insert(text, raw: raw, isTest: isTest, notice: "入力しました（\(text.count)文字）")
        }
        guard let access = AIAccess.current else {
            return insert(text, raw: raw, isTest: isTest, notice: "\(AIProvider.current.missingNotice)、そのまま入力しました")
        }
        polish(text, raw: raw, isTest: isTest, access: access)
    }

    private func updateCanPolish() {
        canPolish = hasFullAccess && PolishSetting.isEnabled && AIAccess.current != nil
    }

    /// 録音中の文を渡して、話の切れ目ごとに整えさせる。画面外では送らない
    private func updateLive() {
        guard canSendLive else { return live.hold() }
        live.update(heard: session.heard, mode: polishMode)
    }

    /// 選んだ文への指示は本文ではないので、整えない
    private var canSendLive: Bool { edit == nil && phase == .recording && isOnScreen && !session.isOffScreen && usesLive }

    private var usesLive: Bool { canPolish && LivePolishSetting.isEnabled }

    private func polish(_ text: String, raw: String, isTest: Bool, access: AIAccess,
                        replacing old: String? = nil) {
        let mode = polishMode
        let words = WordDictionary.allWords
        pending = (text, raw, isTest, old)
        pendingTarget = currentTarget()
        notice = nil
        render()

        let startedAt = Date()
        polishTask = Task { @MainActor [weak self] in
            let result: Result<String, Error>
            do {
                // 録音中に最後まで整え終わっていれば、それを使う
                let ready = old == nil ? try await self?.live.result(for: raw, mode: mode) : nil
                if let ready {
                    result = .success(ready)
                } else {
                    result = .success(try await TextPolisher.polish(text, mode: mode, words: words, access: access))
                }
            } catch {
                result = .failure(error)
            }
            // 取り消された通信の結果は捨てる（認識結果は入力済み）
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.polishTask = nil
            let liveCount = self.live.count
            self.live.reset()
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            switch result {
            case .success(let polished):
                // 本文は個人的な内容を含むので、ログには文字数だけを残す
                SharedLog.add("polish", "✅ 整形（\(mode.rawValue)、\(ms)ms、\(text.count)→\(polished.count)文字、録音中に\(liveCount)回）")
                if let old { return self.replace(old, with: polished, raw: raw) }
                let notice = polished.isEmpty ? "フィラーだけだったので入力しませんでした"
                    : polished == text ? "入力しました（\(text.count)文字）"
                    : "整えて入力しました（\(polished.count)文字）"
                self.deliver(polished, raw: raw, isTest: isTest, notice: notice)
            case .failure(let error):
                let failure = error as? TextPolisher.Failure
                SharedLog.add("polish", "整形失敗（\(mode.rawValue)、\(ms)ms）: \(failure.map { "\($0)" } ?? "unknown")")
                let reason = failure?.notice ?? "整形できなかったため"
                if old != nil { return self.finishSession(notice: "\(reason)、入れ直しませんでした") }
                self.deliver(text, raw: raw, isTest: isTest, notice: "\(reason)、そのまま入力しました")
            }
        }
    }

    /// 直前に入力した文を、いまのモードで整え直す。整うまでは入力欄の文を変えない
    private func redo() {
        guard let old = lastInserted, let access = AIAccess.current else { return }
        guard isBeforeCursor(old) else {
            lastInserted = nil
            restorableRaw = nil
            return finishSession(notice: "カーソルの前が変わったため、入れ直せません")
        }
        polish(WordDictionary.apply(lastRaw, words: WordDictionary.words), raw: lastRaw, isTest: lastIsTest,
               access: access, replacing: old)
    }

    /// 入れ直しの結果で、入力欄の文を置き換える
    private func replace(_ old: String, with text: String, raw: String) {
        stopDeletingAll()
        guard currentTarget() == pendingTarget, isBeforeCursor(old) else {
            lastInserted = nil
            restorableRaw = nil
            return finishSession(notice: "カーソルの前が変わったため、入れ直しませんでした")
        }
        guard !text.isEmpty else { return finishSession(notice: "整える内容が無いため、入れ直しませんでした") }
        for _ in 0..<old.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(text)
        if !lastIsTest { InputHistory.replace(lastHistoryID, from: old, to: text, raw: raw) }
        lastInserted = text
        lastMode = polishMode
        restorableRaw = text == raw ? nil : raw
        keepForCopy(text, isTest: lastIsTest)
        finishSession(notice: "「\(polishMode.title)」で入れ直しました")
    }

    /// 整形を待たずに、整える前の文を入力する。入れ直しの途中なら、入力欄の文をそのまま残す
    private func insertPendingRaw() {
        guard let (text, raw, isTest, old) = pending else { return }
        polishTask?.cancel()
        polishTask = nil
        pending = nil
        live.reset()
        SharedLog.add("polish", "整形を中断")
        guard old == nil else { return finishSession(notice: "入れ直しをやめました") }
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
            $0.mode = polishMode
            $0.savedAt = Date()
        }
        DictationDraft.archive(draftID)
        lastInserted = nil
        restorableRaw = nil
        didCopy = false
        finishSession(notice: "入力先が変わったため、まだ入力していません")
    }

    private func currentTarget() -> InsertionTarget {
        InsertionTarget(document: textDocumentProxy.documentIdentifier,
                        before: textDocumentProxy.documentContextBeforeInput,
                        after: textDocumentProxy.documentContextAfterInput)
    }

    /// 入力欄へ入れて、アイドルに戻る。`text` が `raw` と違えば「認識結果に戻す」を出す
    private func insert(_ text: String, raw: String, isTest: Bool, notice: String) {
        stopDeletingAll()
        SharedLog.add("web", "📝 入力（\(text.count)文字）")
        lastContextAfter = textDocumentProxy.documentContextAfterInput ?? ""
        // 本体アプリの履歴とホームの集計に使う。取り消しても、長い文を入れる途中で拡張が落ちても後から拾えるよう、入れる前に残す
        let draft = DictationDraft.current
        lastHistoryID = isTest ? nil
            : InputHistory.record(text: text, raw: raw, held: draft?.id == draftID ? draft?.historyID : nil)
        if !text.isEmpty { textDocumentProxy.insertText(text) }
        if lastHistoryID != nil {
            // 本体アプリを開かなくても、よく使う語が次の音声入力から効くようにする。履歴を全部読むので裏で行う
            Task.detached(priority: .utility) {
                WordDictionary.refreshAutoWords(from: InputHistory.enteredTexts(in: InputHistory.load()))
            }
        }
        lastIsTest = isTest
        // 整形を待つ間に別の録音が始まっていたら、そちらの文は消さない
        DictationDraft.remove(draftID)
        lastInserted = text
        lastRaw = raw
        lastMode = polishMode
        restorableRaw = text == raw ? nil : raw
        // フィラーだけで何も入れなかったときは、前の文を残す
        if !text.isEmpty { keepForCopy(text, isTest: isTest) }
        finishSession(notice: notice)
    }

    // MARK: - 選んだ文に声で指示する（#198・#232）

    /// 選んだ文は外部へ送るので、整形を使えるときだけ、パスワードでない欄から読む
    private func readSelection() -> String? {
        guard canPolish, composer.isEmpty, !isPasswordField,
              let text = textDocumentProxy.selectedText, !text.allSatisfy(\.isWhitespace) else { return nil }
        return text
    }

    private func updateSelection() {
        let new = readSelection()
        guard new != selection else { return }
        selection = new
        // 選んだ文を帯に出すため、前の案内は消す
        if new != nil, edit == nil { notice = nil }
        render()
    }

    /// 「声で指示」を出せるときの、選んだ文。まだ入力していない文があれば、そちらを先に片付けてもらう
    private var editable: String? {
        guard phase == .idle, let selection, heldDraft == nil else { return nil }
        return selection
    }

    /// `previous` は「もう一度指示」の直前の指示。選択がそのままなら、同じ全文を使う
    private func startEditing(after previous: Edit? = nil) {
        guard phase == .idle else { return }
        selection = readSelection()
        guard let selected = editable, selected.count <= TextPolisher.editLimit else { return render() }
        // 指示の後に、前の聞き取りを自動で再開しない
        wantsResume = false
        let target = currentTarget()
        // 届く文の区切りを実機で見分けるための記録。本文は残さず、空白と文末の記号の番号だけを残す
        let breaks = Set(selected.filter { $0.isWhitespace || "。．.！？!?…".contains($0) }
            .flatMap { $0.unicodeScalars.map { String(format: "U+%04X", $0.value) } })
        SharedLog.add("edit", "声で直す（届いた選択\(selected.count)文字、区切り \(breaks.sorted().joined(separator: " "))）")

        let original: String
        if SelectionText.isSingleSentence(selected) {
            original = selected
        } else if let previous, previous.selected == selected, previous.target == target {
            original = previous.original
        } else {
            let startedAt = Date()
            let copied: String
            switch copiedText(of: selected) {
            case .success(let text): copied = text
            case .failure(let refusal): return finishSession(notice: refusal.notice)
            }
            // 長押しの最中に貼り付けの許可の確認が出ると、指が離れたことを受け取れないかもしれないので、録音を始めない
            guard talkMode != .hold || Date().timeIntervalSince(startedAt) < 0.5 else {
                return finishSession(notice: "コピーした文を読みました。もう一度長押ししてください")
            }
            guard copied.count <= TextPolisher.editLimit else {
                return finishSession(
                    notice: "コピーした文は\(copied.count)文字です。声で指示できるのは\(TextPolisher.editLimit)文字までです")
            }
            SharedLog.add("edit", "コピーした全文を使う（\(copied.count)文字）")
            original = copied
        }
        startRecording(editing: Edit(selected: selected, original: original, target: target,
                                     isTest: TestTyping.isActive))
    }

    private struct CopyRefusal: Error {
        let notice: String
    }

    /// 選んだ後にコピーされた、選択の全文。ここで初めてクリップボードの中身を読む
    private func copiedText(of selected: String) -> Result<String, CopyRefusal> {
        let ask = CopyRefusal(notice: "長い選択は全文が届きません。選んだ文を「コピー」してから、もう一度押してください")
        let pasteboard = UIPasteboard.general
        let changeCount = pasteboard.changeCount
        guard changeCount != copyBaseline else { return .failure(ask) }
        let copied: String
        if let cache = copiedCache, cache.changeCount == changeCount {
            copied = cache.text
        } else if let text = pasteboard.string {
            copied = text
            copiedCache = (changeCount, text)
        } else {
            return .failure(pasteboard.hasStrings
                ? CopyRefusal(notice: "コピーした文を読めません。貼り付けを許可して、もう一度押してください") : ask)
        }
        guard SelectionText.isFullText(copied, of: selected) else {
            return .failure(CopyRefusal(
                notice: "コピーした文が選択と合いません。選んだ文を「コピー」してから、もう一度押してください"))
        }
        return .success(copied)
    }

    /// 聞き取った指示を送る。返ってきても、押されるまで入力欄は変えない
    private func sendEdit(_ raw: String) {
        guard var current = edit, let access = AIAccess.current else {
            edit = nil
            return finishSession(notice: "\(AIProvider.current.missingNotice)、変えていません")
        }
        let instruction = WordDictionary.apply(raw, words: WordDictionary.words)
        let words = WordDictionary.allWords
        current.instruction = instruction
        edit = current
        notice = nil
        render()

        let startedAt = Date()
        let original = current.original
        // やめたときも通信は取り消さない。途中で切っても課金されるので、使用量だけは記録させる
        Task { @MainActor [weak self] in
            let result: Result<TextPolisher.Reply, Error>
            do {
                result = .success(try await TextPolisher.edit(original, instruction: instruction, words: words,
                                                              access: access))
            } catch {
                result = .failure(error)
            }
            guard let self, self.edit?.id == current.id else { return }
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            switch result {
            case .success(let reply):
                // 本文は個人的な内容を含むので、ログには文字数だけを残す
                SharedLog.add("edit", "✅ 声の指示（\(ms)ms、\(original.count)→\(reply.text.count)文字）")
                self.showReply(reply)
            case .failure(let error):
                self.edit = nil
                let failure = error as? TextPolisher.Failure
                SharedLog.add("edit", "声の指示に失敗（\(ms)ms）: \(failure.map { "\($0)" } ?? "unknown")")
                self.finishSession(notice: failure?.editNotice ?? "できなかったため、変えていません")
            }
        }
    }

    private func showReply(_ reply: TextPolisher.Reply) {
        if case .rewrite(let text) = reply, text == edit?.original {
            edit = nil
            return finishSession(notice: "直すところがありませんでした")
        }
        edit?.reply = reply
        didCopy = false
        render()
    }

    /// 結果の左のボタン。「やめる」か「閉じる」
    @objc private func dismissTapped() {
        stopDeletingAll()
        guard case .rewrite = edit?.reply else { return cancelEdit() }
        cancelEdit(notice: "やめました。文は変えていません")
    }

    /// 結果の右のボタン。直した文なら置き換え、答えならもう一度指示する
    @objc private func confirmTapped() {
        stopDeletingAll()
        session.claim(self, hostView: inputView)
        guard let current = edit, let reply = current.reply else { return }
        edit = nil
        switch reply {
        case .rewrite(let text):
            replaceSelection(current, with: text)
        case .answer:
            selection = readSelection()
            render()
            startEditing(after: current)
        }
    }

    /// 選択がそのまま残っているときだけ置き換える
    private func replaceSelection(_ edit: Edit, with text: String) {
        stopDeletingAll()
        guard currentTarget() == edit.target, textDocumentProxy.selectedText == edit.selected else {
            guard !text.isEmpty else { return finishSession(notice: "選択が変わったため、変えていません") }
            keepForCopy(text, isTest: edit.isTest)
            return finishSession(notice: "選択が変わったため、変えていません。直した文は「コピー」で取り出せます")
        }
        if text.isEmpty { textDocumentProxy.deleteBackward() } else { textDocumentProxy.insertText(text) }
        lastInserted = text
        replaced = (edit.original, edit.target)
        restorableRaw = nil
        lastHistoryID = nil
        lastIsTest = edit.isTest
        lastContextAfter = edit.target.after ?? ""
        if !text.isEmpty { keepForCopy(text, isTest: edit.isTest) }
        selection = nil
        finishSession(notice: text.isEmpty ? "選んだ文を消しました"
            : "直しました（\(edit.original.count)→\(text.count)文字）")
    }

    /// 指示をやめる・結果を閉じる。文は変えない
    private func cancelEdit(notice: String? = nil) {
        guard edit != nil else { return }
        session.cancelInstruction()
        edit = nil
        // 答えをコピーした印を、直前の入力の「コピー」に持ち越さない
        didCopy = false
        finishSession(notice: notice)
    }

    /// 声の指示で置き換えた文を、前の文に戻す
    private func restoreReplaced(_ text: String, original: String, target: InsertionTarget) {
        // 全部消したときは比べる文が無いので、カーソルの前後で確かめる
        let unchanged = text.isEmpty ? currentTarget() == target : isBeforeCursor(text)
        lastInserted = nil
        guard unchanged else { return finishSession(notice: "カーソルの前が変わったため、元に戻せません") }
        for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(original)
        finishSession(notice: "元に戻しました")
    }

    // MARK: - コピー

    /// 直前の入力として持つ。試し書きの文はファイルに残さず、前の文のファイルも消す
    private func keepForCopy(_ text: String, isTest: Bool) {
        let input = LastInput(text: text)
        copyable = input
        didCopy = false
        if isTest { LastInput.remove() } else { input.save() }
    }

    /// まだ入力していない文があればそれを、なければ直前の入力をコピーする
    private var copyText: String? {
        // 指示の結果を出している間は、その答えか直した文
        if let reply = edit?.reply { return reply.text.isEmpty ? nil : reply.text }
        // 整形まで済んでいない保留の文は、入力するときと同じく単語帳で直す
        if let draft = heldDraft {
            return draft.text ?? WordDictionary.apply(draft.raw, words: WordDictionary.words)
        }
        guard let copyable, !copyable.isExpired else { return nil }
        return copyable.text
    }

    @objc private func copyTapped() {
        stopDeletingAll()
        // 期限切れで何も無ければ、表示を合わせ直すだけ
        guard hasFullAccess, let text = copyText else { return render() }
        UIPasteboard.general.string = text
        // キーボードがコピーした文は、選んだ文の全文として扱わない
        copyBaseline = UIPasteboard.general.changeCount
        if let draft = heldDraft { DictationDraft.update(draft.id) { $0.isCopied = true } }
        didCopy = true
        notice = "コピーしました。欄をタップして貼り付けてください"
        render()
    }

    /// 録音していないときに、案内を出してアイドルの表示にする
    private func finishSession(notice: String?) {
        self.notice = notice
        render()
    }

    // MARK: - 取り消しと基本キー

    /// 帯の右のボタン。まだ入力していない文があれば「破棄」、なければ「取り消し」
    @objc private func undoTapped() {
        stopDeletingAll()
        if edit != nil { return cancelEdit(notice: "やめました。文は変えていません") }
        if let draft = heldDraft {
            // コピーして使った文は、破棄しても履歴に残す
            if let id = draft.historyID, draft.isCopied != true { InputHistory.delete(id) }
            DictationDraft.remove()
            // 破棄した後に、それより前の文をコピーの対象に戻さない
            copyable = nil
            LastInput.remove()
            didCopy = false
            notice = "破棄しました"
            return render()
        }
        if let text = lastInserted, let replaced {
            return restoreReplaced(text, original: replaced.original, target: replaced.target)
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

    /// 録音中に拡張が落ちたときなど、履歴へ写す前に終わった文を拾う（#231）。録音中の文は、終わったときに写す
    private func archiveHeldDraft() {
        guard phase == .idle, let draft = heldDraft else { return }
        DictationDraft.archive(draft.id)
    }

    /// 直前に入力した文を整えたのと別のモードを選んでいて、入れ直せる
    private var canRedo: Bool {
        canPolish && replaced == nil && lastInserted?.isEmpty == false && lastMode != polishMode
    }

    /// 帯の左下のボタンのタップ
    @objc private func modeTapped() {
        stopDeletingAll()
        select(polishMode.next)
    }

    /// タップの順送りと長押しの一覧から呼ぶ。録音中に替えたときは、止めた後の整形に使う
    private func select(_ mode: PolishMode) {
        guard mode != polishMode, phase != .finalizing, phase != .polishing else { return }
        polishMode = mode
        PolishMode.saved = polishMode
        updateLive()
        // 保留中の文は帯に出したままにする
        notice = heldDraft != nil ? nil
            : "「\(polishMode.title)」に切り替えました" + (canRedo ? "。「入れ直す」で、今の文を整え直せます" : "")
        render()
    }

    /// 帯のボタン。保留中の文があれば「ここに入力」、モードを替えた後は「入れ直す」、なければ「認識結果に戻す」
    @objc private func restoreTapped() {
        stopDeletingAll()
        if let draft = heldDraft {
            draftID = draft.id
            // 整えた後にモードを替えていたら、認識結果から整え直す
            if let text = draft.text, !canPolish || draft.mode == nil || draft.mode == polishMode {
                return insert(text, raw: draft.raw, isTest: draft.isTest, notice: "入力しました（\(text.count)文字）")
            }
            DictationDraft.update(draft.id) { $0.isListening = false }
            return enter(draft.raw, isTest: draft.isTest)
        }
        if canRedo { return redo() }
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
                InputHistory.replace(lastHistoryID, from: text, to: raw, raw: raw)
            }
            lastInserted = raw
            keepForCopy(raw, isTest: lastIsTest)
            notice = "認識結果に戻しました"
        } else {
            lastInserted = nil
            notice = "カーソルの前が変わったため、戻せません"
        }
        render()
    }

    /// カーソルの前が入力した文のままか。長い文や改行のある文では、前後関係の一部しか返らないことがある
    private func isBeforeCursor(_ text: String) -> Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if before.hasSuffix(text) { return true }
        guard !before.isEmpty, text.hasSuffix(before) else { return false }
        if before.count >= 4 { return true }
        // 最後の行しか返らず、それが「・卵」のように短いときは、行の全体とカーソルの後ろの文で確かめる
        let lastLine = text.reversed().prefix { !$0.isNewline }.reversed()
        return lastLine.count < text.count && before.drop(while: \.isNewline).elementsEqual(lastLine)
            && (textDocumentProxy.documentContextAfterInput ?? "") == lastContextAfter
    }

    @objc private func spaceTapped() { type(" ") }
    @objc private func returnTapped() { type("\n") }

    private func type(_ text: String, countsWord: Bool = true) {
        stopDeletingAll()
        cancelEdit()
        insertPendingRaw()
        // 記号で区切ると、パスワードの切れ端が語として残るので、空白か全角の文字までをまとめる（#366）
        let continuesWord = countsWord && text.allSatisfy { $0.isASCII && !$0.isWhitespace }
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
               previous.isASCII, !previous.isWhitespace { return }
        }
        recordTypedWords(word, isTest: typedIsTest)
    }

    /// パスワード・メールアドレス・URL の欄と、試し書きで打った語は残さない
    private func recordTypedWords(_ text: String, isTest: Bool) {
        let keyboardType = textDocumentProxy.keyboardType ?? .default
        guard !isTest, hasFullAccess, !isPasswordField,
              keyboardType != .emailAddress, keyboardType != .URL else { return }
        TypedWords.record(text)
    }

    /// 削除キーを押した。ここでは消さず、押し続けたら連続で消す
    private func deleteTouchDown() {
        cancelEdit()
        insertPendingRaw()
        deleteBeganComposing = !composer.isEmpty
        deleteRepeated = false
        startRepeating {
            $0.deleteRepeated = true
            $0.deleteByKey()
        }
    }

    private func deleteByKey() {
        deleteOnce()
        forgetLastInserted()
        updatePredictions()
    }

    private func deleteOnce() {
        guard !composer.isEmpty else {
            if !typedWord.isEmpty { typedWord.removeLast() }
            return textDocumentProxy.deleteBackward()
        }
        composer.deleteLast()
        showComposition()
    }

    /// カーソルの前を、改行の手前まで消す。行の先頭にいるときは改行を 1 つ消す。
    /// 画面の折り返しは分からない。アプリによっては前の文の一部しか返らず、そこまでになる
    private func deleteLine() {
        typedWord = ""
        forgetLastInserted()
        if deleteBeganComposing {
            composer.clear()
            return showComposition()
        }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let line = before.reversed().prefix { !$0.isNewline }.count
        for _ in 0..<max(1, line) { textDocumentProxy.deleteBackward() }
    }

    /// カーソルの前を、改行もまたいですべて消す（#193）。アプリは前の文を一部しか返さないことがあるので、
    /// 返った分を消しては読み直す。別の操作・音声の文の入力・カーソルの移動があれば、そこで止める
    private func deleteAll() {
        typedWord = ""
        forgetLastInserted()
        if deleteBeganComposing {
            composer.clear()
            return showComposition()
        }
        let document = textDocumentProxy.documentIdentifier
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        // 前の文が空で返っても、行の先頭にいるだけのことがあるので、改行の分を 1 回だけ消してみる
        var emptyCount = textDocumentProxy.documentContextBeforeInput?.isEmpty == false ? 0 : 1
        var remainingSteps = 400
        deleteBeforeCursor()
        deleteAllTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let proxy = self.textDocumentProxy
                remainingSteps -= 1
                // 消しても減らない欄で、いつまでも続けない
                guard remainingSteps > 0, proxy.documentIdentifier == document,
                      (proxy.documentContextAfterInput ?? "") == after else { return self.stopDeletingAll() }
                if proxy.documentContextBeforeInput?.isEmpty == false {
                    emptyCount = 0
                    return self.deleteBeforeCursor()
                }
                emptyCount += 1
                if emptyCount == 1 { self.deleteBeforeCursor() }
                // 消した結果が届くまで間があるので、空が続いてから終える
                if emptyCount >= 5 { self.stopDeletingAll() }
            }
        }
    }

    /// アプリが返した範囲の前の文を消す。空なら 1 文字分だけ消す
    private func deleteBeforeCursor() {
        let count = textDocumentProxy.documentContextBeforeInput?.count ?? 0
        for _ in 0..<max(1, count) { textDocumentProxy.deleteBackward() }
    }

    private func stopDeletingAll() {
        deleteAllTimer?.invalidate()
        deleteAllTimer = nil
    }

    /// 入力中は読みの中を動かさない
    private func moveCursor(_ offset: Int) {
        guard composer.isEmpty else { return }
        typedWord = ""
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    /// 0.4 秒押し続けたら、0.1 秒ごとに繰り返す
    private func startRepeating(_ step: @escaping @MainActor (KeyboardViewController) -> Void) {
        stopRepeating()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        step(self)
                    }
                }
            }
        }
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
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
        let editable = editable
        let canEdit = editable.map { $0.count <= TextPolisher.editLimit } == true
        for button in [kanaPad.editButton, numberPad.editButton, alphabetView.editButton, alphabetNumberView.editButton] {
            button.isHidden = !canEdit
        }
        if let edit, let reply = edit.reply {
            renderReply(reply, for: edit)
        } else if let edit {
            renderEdit(edit)
        } else if let editable, canEdit, session.isReady {
            renderSelection(editable)
        } else {
            renderVoice()
        }
        renderBandButtons(selecting: editable != nil && canEdit)
        // 録音中や変換中に隠すと画面外で録音が続くので、待機中と指示の結果を出している間だけ出す
        keyboardView.hideButton.isHidden = !(phase == .reviewing || (phase == .idle && edit == nil))
        // 帯だけを広げると、下のボタンの上下の余白がなくなる
        heightConstraint?.constant = keyboardView.preferredHeight
    }

    /// 文を選んでいるとき
    private func renderSelection(_ selection: String) {
        if let notice {
            keyboardView.showBand(notice, style: .hint)
        } else {
            keyboardView.showSelection(selection)
        }
        let hold = talkMode == .hold
        keyboardView.showSelectionButtons(replaceTitle: hold ? "長押しで上書き" : "話して上書き",
                                          editTitle: hold ? "長押しで指示" : "声で指示")
    }

    /// 指示の結果。直した文は、「置き換える」を押すまで入力欄に入れない
    private func renderReply(_ reply: TextPolisher.Reply, for edit: Edit) {
        switch reply {
        case .answer(let answer):
            keyboardView.showResult(answer, caption: "答え（文は変えていません）")
            // 長押しのときは、閉じて「長押しで指示」を押し直す
            keyboardView.showResultButtons(dismiss: "閉じる", confirm: talkMode == .hold ? nil : "もう一度指示",
                                           symbol: "pencil")
        case .rewrite(let text):
            keyboardView.showResult(text, caption: text.isEmpty
                ? "選んだ文をすべて消します（まだ消していません）"
                : "直した結果 \(edit.original.count) → \(text.count)文字（まだ置き換えていません）")
            keyboardView.showResultButtons(dismiss: "やめる", confirm: text.isEmpty ? "消す" : "置き換える",
                                           symbol: "checkmark")
        }
    }

    /// 指示を聞き取っているときと、返事を待っているとき
    private func renderEdit(_ edit: Edit) {
        let stopTitle = talkMode == .hold ? "離すと確定" : "タップで停止"
        let heard = session.heard
        func show(_ text: String, _ style: KeyboardView.BandStyle) {
            keyboardView.showInstruction(text, for: edit.original, style: style)
        }
        switch phase {
        case .idle, .opening:
            show("マイクを開いています…", .hint)
            keyboardView.showMic("準備中", symbol: nil, style: .busy, edits: true)
        case .recording where session.isReopening:
            show("マイクを開き直しています…", .hint)
            keyboardView.showMic(stopTitle, symbol: nil, style: .busy, edits: true)
        case .recording:
            if heard.isEmpty { show("指示や質問を話してください", .cue) } else { show(heard, .transcript) }
            keyboardView.showMic(stopTitle, symbol: heard.isEmpty ? "circle.fill" : "stop.fill", style: .recording,
                                 edits: true)
        case .finalizing, .polishing, .reviewing:
            show(edit.instruction ?? heard, .settled)
            keyboardView.showMic("考えています", symbol: nil, style: .busy, edits: true)
        }
    }

    private func renderVoice() {
        let hold = talkMode == .hold
        switch phase {
        case .idle:
            let draft = heldDraft
            let guide = hold ? "ボタンを押している間だけ録音します" : "ボタンを押して話すと、ここに文字が出ます"
            if !hasFullAccess {
                keyboardView.showBand("フルアクセスをオンにしてください", style: .hint)
            } else if let notice, let draft {
                keyboardView.showHeld(draft.text ?? draft.raw, notice: notice)
            } else if let notice {
                keyboardView.showBand(notice, style: .hint)
            } else if let draft {
                keyboardView.showBand(draft.text ?? draft.raw, style: .settled)
            } else if let selection, selection.count > TextPolisher.editLimit {
                let count = SelectionText.isSingleSentence(selection) ? "\(selection.count)文字を選んでいます。" : ""
                keyboardView.showBand("\(count)声で指示できるのは\(TextPolisher.editLimit)文字までです", style: .hint)
            } else if !hold, AppRecording.isLapsed {
                // 長押しは、アプリを移ると指が離れて録音が終わるので出さない
                keyboardView.showBand("今は、アプリを移ると声が途切れます。kakitori を開くと直ります", style: .hint)
            } else if let text = copyText {
                // 帯は末尾が見えるので、冒頭だけにして渡す
                let head = text.prefix(24).split(whereSeparator: \.isNewline).joined(separator: " ")
                keyboardView.showBand("直前の入力：\(head)\(text.count > 24 ? "…" : "")", style: .settled)
            } else {
                keyboardView.showBand(guide, style: .hint)
            }
            if session.isReady {
                let title = hold ? "長押しで話す" : draft == nil ? "話す" : "続きを話す"
                keyboardView.showMic(title, symbol: "mic.fill", style: .idle)
            } else {
                keyboardView.showMic("準備中", symbol: nil, style: .busy)
            }
        case .opening:
            keyboardView.showBand("マイクを開いています…", style: .hint)
            keyboardView.showMic("準備中", symbol: nil, style: .busy)
        case .recording:
            let heard = session.heard
            if session.isReopening {
                keyboardView.showBand("マイクを開き直しています…", style: .hint)
                keyboardView.showMic(hold ? "離すと確定" : "タップで停止", symbol: nil, style: .busy)
            } else if heard.isEmpty {
                keyboardView.showBand("どうぞ、話してください", style: .cue)
                keyboardView.showMic("", symbol: "circle.fill", style: .recording)
                keyboardView.micButton.accessibilityLabel = "話してOK"
            } else {
                showHeard(heard, otherwise: .transcript)
                keyboardView.showMic(hold ? "離すと確定" : "タップで停止", symbol: "stop.fill", style: .recording)
            }
        case .finalizing:
            let heard = session.heard
            if heard.isEmpty {
                keyboardView.showBand("変換中…", style: .settled)
            } else {
                showHeard(heard, otherwise: .settled)
            }
            keyboardView.showMic("変換中", symbol: nil, style: .busy)
        case .polishing:
            if let pending, pending.replacing == nil, let shown = live.display(for: pending.raw) {
                keyboardView.showTranscript(polished: shown.polished, rest: shown.rest)
            } else {
                keyboardView.showBand(pending?.text ?? "", style: .settled)
            }
            keyboardView.showMic("整形中", symbol: nil, style: .busy)
        case .reviewing:
            // 指示の結果は `renderReply` が出す
            break
        }
    }

    /// 帯の下の段と、面を切り替えるキー。`selecting` は「声で指示」を出しているとき
    private func renderBandButtons(selecting: Bool) {
        // 下の段の左は、聞き取り中は話し方の例、結果を出している間は話した指示
        let note: String? = edit.flatMap { edit in
            guard let instruction = edit.instruction else { return "例：短くして／何文字？／金曜は入ってる？" }
            return edit.reply == nil ? nil : "指示：\(instruction)"
        }
        keyboardView.setEditing(selecting || edit != nil, note: note)
        keyboardView.showMode(canPolish && edit == nil ? polishMode : nil,
                              isEnabled: phase != .finalizing && phase != .polishing)
        keyboardView.kanaButton.isEnabled = canSwitchFace
        keyboardView.alphabetButton.isEnabled = canSwitchFace
        let holding = phase == .idle && heldDraft != nil
        if edit != nil {
            KeyboardView.setBandButton(keyboardView.undoButton, title: "やめる", symbol: "xmark", label: "指示をやめる")
        } else if replaced != nil {
            KeyboardView.setBandButton(keyboardView.undoButton, title: "元に戻す", symbol: "arrow.uturn.backward",
                                       label: "置き換える前の文に戻す")
        } else {
            KeyboardView.setBandButton(keyboardView.undoButton, title: holding ? "破棄" : "取消",
                                       symbol: holding ? "trash" : "arrow.uturn.backward",
                                       label: holding ? "破棄" : "取り消し")
        }
        keyboardView.undoButton.isEnabled = edit != nil || holding
            || (phase == .idle && (replaced != nil || lastInserted?.isEmpty == false))
        // 文を選んだまま取り消すと、選んだ文のほうが消える
        // 結果を出している間は、下の大きいボタンでやめる
        keyboardView.undoButton.isHidden = selecting || phase == .reviewing
        KeyboardView.setBandButton(keyboardView.restoreButton, title: holding ? "入力" : canRedo ? "入れ直す" : "原文",
                                   symbol: holding ? "text.insert"
                                       : canRedo ? "arrow.triangle.2.circlepath" : "waveform",
                                   label: holding ? "ここに入力"
                                       : canRedo ? "\(polishMode.title)で入れ直す" : "認識結果に戻す")
        KeyboardView.setBandButton(keyboardView.copyButton, title: didCopy ? "済み" : "コピー",
                                   symbol: didCopy ? "checkmark" : "doc.on.doc",
                                   label: didCopy ? "コピーしました" : "コピー")
        keyboardView.copyButton.configuration?.baseForegroundColor = didCopy ? .systemGreen : .label
        // 文を選んでいる間は、直した文を入れられなかった案内を出しているときと、指示の結果を出しているときだけ
        keyboardView.copyButton.isHidden = !hasFullAccess || copyText == nil
            || (phase != .reviewing && (phase != .idle || edit != nil || (selecting && notice == nil)))
        keyboardView.restoreButton.isHidden = selecting || edit != nil || phase != .idle || (!holding && !canRedo && restorableRaw == nil)
    }

    /// 聞き取った文を帯に出す。録音中に整えているときは、整えた文と、まだの続きを分ける
    private func showHeard(_ heard: String, otherwise style: KeyboardView.BandStyle) {
        if let shown = live.display(for: heard) {
            keyboardView.showTranscript(polished: shown.polished, rest: shown.rest)
        } else if usesLive, live.isWorking {
            keyboardView.showTranscript(polished: "", rest: heard)
        } else {
            keyboardView.showBand(heard, style: style)
        }
    }

    /// 入力欄がダークの外観を求めているときは、端末がライトでも合わせる
    private func applyKeyboardAppearance() {
        overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
    }

    // MARK: - UI

    private func buildUI() {
        guard let root = inputView else { return }
        root.allowsSelfSizing = true

        for view in [keyboardView, kanaPad, numberPad, alphabetView, alphabetNumberView] {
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
        heightConstraint = height

        let mic = keyboardView.micButton
        mic.addTarget(self, action: #selector(micTouchDown), for: .touchDown)
        mic.addTarget(self, action: #selector(micTouchUpInside), for: .touchUpInside)
        mic.addTarget(self, action: #selector(micReleased), for: [.touchUpOutside, .touchCancel])

        let edit = keyboardView.editButton
        edit.addTarget(self, action: #selector(editTouchDown), for: .touchDown)
        edit.addTarget(self, action: #selector(editTouchUpInside), for: .touchUpInside)
        edit.addTarget(self, action: #selector(micReleased), for: [.touchUpOutside, .touchCancel])

        keyboardView.dismissButton.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)
        keyboardView.confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)

        keyboardView.copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        keyboardView.modeButton.addTarget(self, action: #selector(modeTapped), for: .touchUpInside)
        keyboardView.onSelectMode = { [weak self] in self?.select($0) }
        keyboardView.undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        keyboardView.restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        for button in [keyboardView.globeButton, kanaPad.globeButton, numberPad.globeButton,
                       alphabetView.globeButton,
                       alphabetNumberView.globeButton] {
            button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        for button in [keyboardView.hideButton, kanaPad.hideButton, numberPad.hideButton,
                       alphabetView.hideButton, alphabetNumberView.hideButton] {
            button.addTarget(self, action: #selector(hideTapped), for: .touchUpInside)
        }
        kanaPad.onAction = { [weak self] in self?.perform($0) }
        numberPad.onAction = { [weak self] in self?.perform($0) }
        alphabetView.onAction = { [weak self] in self?.perform($0) }
        alphabetNumberView.onAction = { [weak self] in self?.perform($0) }
        kanaPad.onSelectCandidate = { [weak self] in self?.selectCandidate($0) }
        alphabetView.onSelectPrediction = { [weak self] in self?.selectPrediction($0, typed: $1) }
        composer.onCorrection = { [weak self] in self?.renderCandidates(keepingPosition: true) }
        keyboardView.kanaButton.addAction(UIAction { [weak self] _ in self?.switchFace(.kana) },
                                          for: .touchUpInside)
        keyboardView.alphabetButton.addAction(UIAction { [weak self] _ in self?.switchFace(.alphabet) },
                                              for: .touchUpInside)
        keyboardView.spaceButton.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)
        keyboardView.returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        keyboardView.deleteButton.onAction = { [weak self] in self?.perform($0) }
    }
}

// MARK: - 録音の通知

extension KeyboardViewController: DictationSessionOwner {
    func dictationChanged() {
        updateLive()
        render()
        resumeIfNeeded()
    }

    func dictationStarted() {
        haptic?.impactOccurred()
    }

    func dictationHeard(rms: Float) {
        keyboardView.setLevel(CGFloat(min(1, rms * 8)))
        // 引き継いだ録音が生きていると分かったら、後で中断しても勝手に再開しない。
        // 戻った直後は、止まる前に溜まった音声が届くことがあるので数秒待つ。無音は生きている印にしない
        if rms > 0, Date().timeIntervalSince(appearedAt) > 3 { wantsResume = false }
    }

    func dictationHostBecameActive() {
        guard isOnScreen else { return }
        // 本体アプリで整形の設定や AI を変えて戻ったとき
        updateCanPolish()
        selection = readSelection()
        session.syncAppRecording()
        archiveHeldDraft()
        render()
        appearedAt = Date()
        wantsResume = true
        resumeIfNeeded()
    }

    func dictationFinished(_ outcome: DictationSession.Outcome) {
        switch outcome {
        case .enter(let raw, let isTest, let id):
            draftID = id
            enter(raw, isTest: isTest)
        case .instruction(let raw):
            sendEdit(raw)
        case .ended(let notice):
            edit = nil
            live.reset()
            finishSession(notice: notice)
            resumeIfNeeded()
        }
    }
}
