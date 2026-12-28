import AVFoundation
import UIKit

/// 録音を表示している画面（`KeyboardViewController`）
@MainActor
protocol DictationSessionOwner: AnyObject {
    /// 状態か途中の文が変わった
    func dictationChanged()
    /// マイクが実際に開いた
    func dictationStarted()
    /// 音声が届いた
    func dictationHeard(rms: Float)
    /// 録音が終わった。呼ぶ時点で `DictationSession` は idle に戻っている
    func dictationFinished(_ outcome: DictationSession.Outcome)
    /// 入力先のアプリが前面に戻った。画面が作り直されず、出た通知が来ないことがある
    func dictationHostBecameActive()
}

/// 録音と文字起こし。別のアプリや入力欄へ移ると、キーボードの画面は外れたり作り直されたりするが、
/// 録音は続けたいので、画面ではなくプロセスで 1 つだけ持つ（#112）。画面は出るたびに `claim` で引き継ぐ。
/// 単語帳・整形・入力は画面側で行う
@MainActor
final class DictationSession {
    enum Phase {
        case idle
        /// マイクを開いている途中。まだ話せない
        case opening
        /// マイクが開いている
        case recording
        /// 録音を止めて、確定した文字起こしを待っている
        case finalizing
    }

    enum Outcome {
        /// ボタンで止めた。`raw`（認識結果）を入力する
        case enter(raw: String, isTest: Bool, draftID: UUID?)
        /// 選んだ文の直し方（#198）を聞き取った。入力はしない
        case instruction(raw: String)
        /// 入力するものが無い。まだ入力していない文は `DictationDraft` に残る
        case ended(notice: String?)
    }

    static let shared = DictationSession()

    /// 画面から外れたまま録音を続けられる長さ。止める手段が見えないので、超えたら確定して保持する
    private static let offScreenLimit: TimeInterval = 60

    /// 開く・開き直すのを待つ長さ。返ってこないことがあるので、過ぎたら諦める
    private static let openLimit: TimeInterval = 8
    /// 音が戻らないまま、続けて開き直す回数の上限
    private static let reopenLimit = 2

    private(set) var phase = Phase.idle
    /// 録音中に音が届かなくなり、マイクを開き直している
    var isReopening: Bool { reopeningSince != nil }
    /// この録音より前に聞き取って、まだ入力していない文を含めた、ここまでの認識結果
    var heard: String { baseText + partialText }
    var isReady: Bool { webCapture.isReady || AppRecording.isAvailable }

    // 本体アプリで録音しているとき（#160）の番号と、状態を見に行くタイマー。画面が外れても録音は本体アプリで続く
    private var remoteID: UUID?
    private var remoteTimer: Timer?
    private var remoteRequestedAt = Date()

    private let webCapture = WebAudioCapture()
    /// 録音中の文字起こし。コールバックは自分がこれと同じときだけ受け付け、前の録音の結果が混ざらないようにする
    private var transcriber: Transcriber?
    private var partialText = ""
    private var baseText = ""
    /// この録音が書き込む `DictationDraft` の番号
    private var draftID: UUID?
    /// 試し書きで始めたか。記録の時点では画面が閉じていることがあるので、始めた時点で決める
    private var isTest = false
    /// 選んだ文の直し方を聞き取っている（#198）。本文として入力や再開をされないように、
    /// `DictationDraft` には残さず、画面が外れたら取りやめる
    private(set) var isInstruction = false
    /// ボタンを押さずに録音が終わる（中断・時間切れなど）。確定した文は入力せずに保持する
    private var keepsResult = false
    private var finalizeTimer: Timer?

    private weak var owner: DictationSessionOwner?
    /// `owner` の番号。画面が破棄される途中では弱参照が先に消えるので、番号で見分ける
    private var ownerID: ObjectIdentifier?
    /// 停止ボタンを押した画面。確定を待つ間に別の画面へ替わったら、そこへは入れない
    private var stoppedBy: ObjectIdentifier?
    private var isVisible = false
    private var isHostInBackground = false
    private var offScreenTimer: Timer?
    /// 画面外の録音を続けてよい期限。拡張が止められている間は `Timer` が進まないので、戻ったときにも見る。
    /// 期限を過ぎたら次の録音まで残し、文の保存時刻がこれより後にならないようにする
    private var offScreenDeadline: Date?
    private var offScreenSamples = 0
    private var offScreenSilentSamples = 0

    // 音が届いているかの監視（#140）。iOS がマイクをミュートしたまま戻さないと、
    // 録音は「続いている」のに声が入らない。画面が出ている間だけ見て、止まっていれば開き直す
    private var watchTimer: Timer?
    private var lastTickAt = Date()
    /// 監視の起点。画面が戻った直後や拡張が止められていた後は、ここから数え直す
    private var watchFrom = Date()
    /// 最後に音声が届いた時刻（無音も含む）
    private var lastAudioAt = Date()
    /// 最後に無音（完全なゼロ）でない音声が届いた時刻。静かな部屋でも普通はゼロにならない
    private var lastSoundAt = Date()
    private var reopeningSince: Date?
    /// 開き直しをまだ始めていない。次の監視で始める
    private var isReopenPending = false
    private var reopenCount = 0
    private var reopenedAt = Date.distantPast
    /// 文を保持して終えるときに、いつもの案内の代わりに出す理由
    private var endNotice: String?

    private var webSamples = 0
    private var webPeakRMS: Float = 0
    private var webStartedAt: Date?
    private let webFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: WebAudioCapture.sampleRate, channels: 1, interleaved: true)!

    private init() {
        // 本体アプリが状態を書いたら、タイマーを待たずに読む（波と文字が遅れないように）
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { DictationSession.shared.pollRemote() } }
            },
            AppRecording.Signal.update.name, nil, .deliverImmediately)

        webCapture.onReady = { [weak self] in
            SharedLog.add("web", "WebView 準備完了")
            self?.owner?.dictationChanged()
        }
        webCapture.onStarted = { [weak self] in self?.captureStarted() }
        webCapture.onAudio = { [weak self] data, rms in self?.append(data, rms: rms) }
        webCapture.onEnded = { [weak self] reason in self?.captureEnded(reason) }

        // ホストのアプリが背面に回っても、画面が外れた通知は来ないことがある
        let center = NotificationCenter.default
        center.addObserver(forName: .NSExtensionHostDidEnterBackground, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHostInBackground(true) }
        }
        center.addObserver(forName: .NSExtensionHostWillEnterForeground, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHostInBackground(false) }
        }
        center.addObserver(forName: .NSExtensionHostDidBecomeActive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.owner?.dictationHostBecameActive() }
        }
    }

    // MARK: - 画面との結びつき

    /// 画面を出した。録音中なら、以後はこの画面が表示と入力を受け持つ。`WKWebView` も表示中のビューへ移す
    func claim(_ owner: DictationSessionOwner, hostView: UIView?) {
        // 直す文は前の画面が持っているので、指示の録音は引き継がない
        if ownerID != ObjectIdentifier(owner) { cancelInstruction() }
        if isOffScreen || ownerID != ObjectIdentifier(owner) { watchFrom = Date() }
        self.owner = owner
        ownerID = ObjectIdentifier(owner)
        isVisible = true
        isHostInBackground = false
        if let hostView { webCapture.attach(to: hostView) }
        updateOffScreen()
    }

    /// 本体アプリの録音を画面に反映する。移った先のキーボードが別のプロセスでも、ここで引き継ぐ
    func syncAppRecording() {
        if remoteID != nil { return pollRemote() }
        guard phase == .idle, let state = AppRecording.state else { return }
        guard let draft = DictationDraft.current, draft.id == state.id else {
            // 文が破棄されたなど、受け取る先の無い録音は止める
            if state.phase == .done { AppRecording.clear() } else { AppRecording.cancel(state.id) }
            return
        }
        guard state.phase == .done || AppRecording.isAvailable else {
            // 本体アプリが途中で終わった。聞き取れたところまでを持っておく
            DictationDraft.update(draft.id) { $0.raw += state.text }
            return AppRecording.clear()
        }
        adopt(draft)
        pollRemote()
    }

    private func adopt(_ draft: DictationDraft, isInstruction: Bool = false) {
        self.isInstruction = isInstruction
        remoteID = draft.id
        draftID = draft.id
        baseText = draft.raw
        partialText = ""
        isTest = draft.isTest
        keepsResult = false
        stoppedBy = nil
        endNotice = nil
        phase = .opening
        remoteRequestedAt = Date()
        remoteTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollRemote() }
        }
    }

    private func pollRemote() {
        guard let id = remoteID, !isOffScreen else { return }
        // 別のキーボードが受け取り終えたか、破棄された
        guard isInstruction || DictationDraft.current?.id == id else { return finish(.ended(notice: nil)) }
        guard let state = AppRecording.state, state.id == id else {
            if Date().timeIntervalSince(remoteRequestedAt) > AppRecording.responseLimit {
                keepsResult = true
                endNotice = "本体アプリが応答しません。kakitori で待機を始め直してください"
                commit(partialText)
            }
            return
        }
        partialText = state.text
        switch state.phase {
        case .done:
            // 停止ボタンを押さずに終わった録音は、入力せずに持っておく
            if stoppedBy == nil { keepsResult = true }
            endNotice = state.notice
            AppRecording.clear()
            commit(state.text)
        case .recording, .finalizing:
            guard AppRecording.isAvailable else {
                keepsResult = true
                endNotice = "本体アプリが終了しました"
                AppRecording.clear()
                return commit(partialText)
            }
            if state.phase == .finalizing {
                phase = .finalizing
            } else if phase == .opening {
                phase = .recording
                owner?.dictationStarted()
            } else if phase == .recording {
                owner?.dictationHeard(rms: state.level)
            }
            owner?.dictationChanged()
        }
    }

    /// 画面が外れた。別の画面がすでに引き継いでいれば何もしない
    func release(_ owner: DictationSessionOwner) {
        guard ownerID == ObjectIdentifier(owner) else { return }
        isVisible = false
        cancelInstruction()
        stoppedBy = nil
        // 確定を待たずにプロセスが止まっても残るように、途中結果を先に保存する
        saveHeard()
        // 長押しは指が離れた状態で録音できない
        if TalkMode.current == .hold, phase == .opening || phase == .recording {
            keepsResult = true
            endCapture()
        }
        updateOffScreen()
    }

    private func setHostInBackground(_ background: Bool) {
        isHostInBackground = background
        if background { cancelInstruction() }
        if background { saveHeard() } else { watchFrom = Date() }
        updateOffScreen()
    }

    var isOffScreen: Bool { !isVisible || isHostInBackground }

    private func updateOffScreen() {
        guard isOffScreen, remoteID == nil, phase == .opening || phase == .recording else {
            offScreenTimer?.invalidate()
            offScreenTimer = nil
            guard !isOffScreen else { return }
            logOffScreenAudio()
            guard let deadline = offScreenDeadline else { return }
            if phase != .idle, isTakenOver { return abandon() }
            if Date() < deadline {
                offScreenDeadline = nil
            } else if phase == .opening || phase == .recording {
                expire()
            }
            return
        }
        guard offScreenTimer == nil else { return }
        SharedLog.add("web", "画面から外れたが録音を続ける（phase=\(phase)）")
        offScreenDeadline = Date().addingTimeInterval(Self.offScreenLimit)
        offScreenTimer = Timer.scheduledTimer(withTimeInterval: Self.offScreenLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
    }

    /// 画面外の録音が上限に達した。入力せず、確定した文を持っておく
    private func expire() {
        SharedLog.add("web", "画面外の録音が上限に達したため確定")
        offScreenTimer?.invalidate()
        offScreenTimer = nil
        keepsResult = true
        endCapture()
    }

    /// 移った先のキーボードは別のプロセスで立ち上がることがあり、文を引き継いで自分の録音を始める（#153）。
    /// そのとき `DictationDraft` は新しい番号に替わるか、入力・破棄されて無くなる
    private var isTakenOver: Bool { !isInstruction && DictationDraft.current?.id != draftID }

    /// 引き継がれた録音を捨てる。続けると、マイクと音声認識を二重に使い、戻ったときに同じ文を二度入れてしまう
    private func abandon() {
        SharedLog.add("web", "別のキーボードが文を引き継いだため録音を終える")
        offScreenDeadline = nil
        finish(.ended(notice: nil))
    }

    /// 背面で録音が続いたかを実機で確かめるための記録。本文は残さない
    private func logOffScreenAudio() {
        guard offScreenSamples > 0 else { return }
        SharedLog.add("web", String(format: "画面外で受け取った音声 %.1f秒（うち無音 %.1f秒）",
                                    Double(offScreenSamples) / WebAudioCapture.sampleRate,
                                    Double(offScreenSilentSamples) / WebAudioCapture.sampleRate))
        offScreenSamples = 0
        offScreenSilentSamples = 0
    }

    // MARK: - 録音

    /// まだ入力していない文があれば、その続きとして聞き取る。
    /// `isInstruction` は選んだ文の直し方を聞き取るときで、残っている文とは混ぜない
    func start(isInstruction: Bool = false) {
        guard phase == .idle else { return }
        SharedLog.add("web", "録音開始 mic権限=\(AVAudioApplication.shared.recordPermission == .granted)")
        partialText = ""
        webSamples = 0
        webPeakRMS = 0
        offScreenSamples = 0
        offScreenSilentSamples = 0
        webStartedAt = Date()
        offScreenDeadline = nil
        self.isInstruction = isInstruction
        let previous = isInstruction ? nil : DictationDraft.current
        baseText = previous?.raw ?? ""
        // 追えていなかった本体アプリの録音があれば、聞き取れたところまでを引き継いで止める
        if let previous, let state = AppRecording.state, state.id == previous.id {
            baseText += state.text
            AppRecording.cancel(state.id)
        }
        // 続きは、話し始めたときの判定を引き継ぐ（#101）
        isTest = baseText.isEmpty ? TestTyping.isActive : previous?.isTest == true
        var draft = DictationDraft(raw: baseText, isTest: isTest)
        // 本体アプリで録音するときは、開き直してもキーボードでの録音は始めない
        let usesApp = AppRecording.isAvailable
        if usesApp { draft.isListening = false }
        // 続きを足した文は、履歴でも同じ記録にまとめる。その記録を人が消していたら、新しく残す
        if let previous, !baseText.isEmpty {
            draft.historyID = previous.historyID.flatMap { InputHistory.contains($0) ? $0 : nil }
            draft.isCopied = previous.isCopied
        }
        if !isInstruction { draft.save() }
        draftID = draft.id
        keepsResult = false
        stoppedBy = nil
        endNotice = nil
        reopenCount = 0
        reopenedAt = .distantPast

        if usesApp {
            SharedLog.add("web", "本体アプリで録音する")
            AppRecording.clear()
            adopt(draft, isInstruction: isInstruction)
            AppRecording.requestStart(draft.id)
            owner?.dictationChanged()
            return
        }
        startTranscriber()
        phase = .opening
        startWatching()
        webCapture.start()
        owner?.dictationChanged()
    }

    /// 停止ボタン
    func stop() {
        stoppedBy = ownerID
        endCapture()
    }

    /// まだ何も聞き取れていない録音を取りやめる（#189）。何も残さず、確定も待たない
    func cancel() {
        guard phase == .opening || phase == .recording, heard.isEmpty else { return }
        SharedLog.add("web", "録音を取りやめる")
        DictationDraft.remove(draftID)
        finish(.ended(notice: nil))
    }

    /// 指示の聞き取りを取りやめる。聞き取った指示は捨てる
    func cancelInstruction() {
        guard isInstruction, phase != .idle else { return }
        SharedLog.add("web", "指示の録音を取りやめる")
        finish(.ended(notice: nil))
    }

    /// 録音を止める。開き直しを待っていてマイクが閉じているときも、止めたことにして先へ進む
    private func endCapture() {
        if let remoteID {
            AppRecording.requestStop(remoteID)
            phase = .finalizing
            owner?.dictationChanged()
        } else if webCapture.isCapturing {
            webCapture.stop()
        } else {
            captureEnded("stopped")
        }
    }

    private func captureStarted() {
        guard webCapture.isCapturing else { return }
        lastAudioAt = Date()
        lastSoundAt = Date()
        if phase == .recording, isReopening, !isReopenPending {
            SharedLog.add("web", "✅ マイクを開き直した")
            reopeningSince = nil
            reopenedAt = Date()
            owner?.dictationStarted()
            owner?.dictationChanged()
            return
        }
        guard phase == .opening else { return }
        let ms = Int((Date().timeIntervalSince(webStartedAt ?? Date())) * 1000)
        SharedLog.add("web", "✅ マイク起動成功（\(ms)ms）")
        logMemory("録音開始")
        phase = .recording
        owner?.dictationStarted()
        owner?.dictationChanged()
    }

    private func append(_ data: Data, rms: Float) {
        let frames = data.count / 2
        guard frames > 0 else { return }
        webSamples += frames
        webPeakRMS = max(webPeakRMS, rms)
        if isOffScreen {
            offScreenSamples += frames
            if rms == 0 { offScreenSilentSamples += frames }
        }
        lastAudioAt = Date()
        if rms > 0 {
            lastSoundAt = Date()
            // 開き直してすぐまた止まるのを繰り返さないよう、しばらく続いてから数え直す
            if reopenCount > 0, !isReopening, Date().timeIntervalSince(reopenedAt) > 5 { reopenCount = 0 }
        }
        transcriber?.append(data)
        if phase == .recording { owner?.dictationHeard(rms: rms) }
    }

    /// ニューラル変換を試している間は、録音と同居したときのメモリも残す（#248）
    private func logMemory(_ moment: String) {
        guard NeuralKanaModel.current != .off else { return }
        SharedLog.add("zenz", "\(moment)（\(MemoryUsage.summary)）")
    }

    private func captureEnded(_ reason: String) {
        SharedLog.add("web", String(format: "⏹ 終了(%@) %.1f秒 rms最大=%.3f",
                                    reason, Double(webSamples) / WebAudioCapture.sampleRate, webPeakRMS))
        logMemory("録音終了")
        switch phase {
        case .opening:
            // 開ききる前に止めた（長押しが短すぎた・続きを話さず入力する）か、開くのに失敗した
            if reason != "stopped" {
                stopListening()
                finish(.ended(notice: "マイクを開けませんでした"))
            } else if keepsResult {
                commit("")
            } else if TalkMode.current == .tap, !baseText.isEmpty {
                commit("")
            } else {
                stopListening()
                finish(.ended(notice: TalkMode.current == .hold ? "長押ししたまま話してください" : nil))
            }
        case .recording:
            // 画面が出ている間の中断は、マイクを開き直して続ける
            if reason != "stopped", !isOffScreen { return requestReopen(reason) }
            // "stopped" はボタンか時間切れで止めたとき。それ以外は中断なので、入力せずに持っておく
            if reason != "stopped" { keepsResult = true }
            if !keepsResult { stopListening() }
            finalizeRecording()
            owner?.dictationChanged()
        case .idle, .finalizing:
            break
        }
    }

    /// 音声の終わりを認識へ伝えて、確定した結果を待つ
    private func finalizeRecording() {
        phase = .finalizing
        stopWatching()
        offScreenTimer?.invalidate()
        offScreenTimer = nil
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

    private func saveHeard() {
        guard phase != .idle, remoteID == nil else { return }
        let raw = heard
        let time = recordedTime
        DictationDraft.update(draftID) {
            $0.raw = raw
            $0.savedAt = time
        }
    }

    /// 文の保存時刻。自動再開の 5 分はここから数える。拡張が長く止められてから戻っても、
    /// 画面外の録音の期限より後にはしない（古い録音を勝手に再開しない）
    private var recordedTime: Date { min(Date(), offScreenDeadline ?? .distantFuture) }

    // MARK: - 音が届いているかの監視

    private func startWatching() {
        stopWatching()
        let now = Date()
        (lastTickAt, watchFrom, lastAudioAt, lastSoundAt) = (now, now, now, now)
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAudio() }
        }
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        reopeningSince = nil
        isReopenPending = false
    }

    private func checkAudio() {
        let now = Date()
        // 拡張が止められていた間は音声も届かない。その時間は数えない
        if now.timeIntervalSince(lastTickAt) > 3 { watchFrom = now }
        lastTickAt = now
        guard !isOffScreen else {
            if isTakenOver { abandon() }
            return
        }
        func elapsed(since date: Date) -> TimeInterval { now.timeIntervalSince(max(date, watchFrom)) }

        switch phase {
        case .opening:
            guard elapsed(since: webStartedAt ?? now) > Self.openLimit else { return }
            let reason = "open-timeout"
            if webCapture.isCapturing { webCapture.reset(reason: reason) } else { captureEnded(reason) }
        case .recording:
            if let since = reopeningSince {
                if elapsed(since: since) > Self.openLimit {
                    giveUp()
                } else if isReopenPending, webCapture.isReady {
                    isReopenPending = false
                    webCapture.reopen()
                }
            } else if elapsed(since: lastAudioAt) > 3 {
                requestReopen("音声が届かない")
            } else if webCapture.isMuted, elapsed(since: lastSoundAt) > 2 {
                requestReopen("ミュートされたまま")
            } else if elapsed(since: lastSoundAt) > 6 {
                requestReopen("無音が続く")
            }
        case .idle, .finalizing:
            break
        }
    }

    /// 文字起こしは続けたまま、マイクを開き直す。すぐには開けないことがあるので、次の監視で始める
    private func requestReopen(_ reason: String) {
        guard reopenCount < Self.reopenLimit else { return giveUp() }
        reopenCount += 1
        SharedLog.add("web", "マイクを開き直す（\(reason)、\(reopenCount)回目）")
        reopeningSince = Date()
        isReopenPending = true
        owner?.dictationChanged()
    }

    /// 開き直しても音が戻らない。確定した文を持っておき、自動では再開しない
    private func giveUp() {
        SharedLog.add("web", "マイクの音が戻らないため終了")
        keepsResult = true
        endNotice = "マイクの音が届かなくなりました。ボタンを押して話し直してください"
        stopListening()
        endCapture()
        webCapture.reset(reason: "stopped")
    }

    // MARK: - 文字起こし

    private func startTranscriber() {
        let transcriber = Transcriber(sourceFormat: webFormat)
        transcriber.onText = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.partialText = text
            self.saveHeard()
            self.owner?.dictationChanged()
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
                self.stopListening()
                self.finish(.ended(notice: Transcriber.notice(for: error)))
            } else {
                self.commit(self.partialText)
            }
        }
        self.transcriber = transcriber
        transcriber.start()
    }

    /// 確定した認識結果を受け取って録音を終える。停止ボタンを押した画面が出たままのときだけ入力へ回す
    private func commit(_ last: String) {
        let raw = baseText + last
        if isInstruction {
            // 止めるボタンを押さずに終わった指示は、途中で切れているかもしれないので使わない
            guard !keepsResult, !raw.isEmpty, !isOffScreen, stoppedBy == ownerID else {
                return finish(.ended(notice: endNotice ?? "指示を聞き取れませんでした"))
            }
            return finish(.instruction(raw: raw))
        }
        if keepsResult {
            let time = recordedTime
            DictationDraft.update(draftID) {
                $0.raw = raw
                $0.savedAt = time
            }
            DictationDraft.archive(draftID)
            return finish(.ended(notice: endNotice ?? (raw.isEmpty ? nil : "まだ入力していない文があります")))
        }
        guard !raw.isEmpty else {
            DictationDraft.remove(draftID)
            return finish(.ended(notice: "聞き取れませんでした"))
        }
        DictationDraft.update(draftID) {
            $0.raw = raw
            $0.isListening = false
        }
        guard !isOffScreen, stoppedBy == ownerID else {
            DictationDraft.archive(draftID)
            return finish(.ended(notice: "まだ入力していない文があります"))
        }
        finish(.enter(raw: raw, isTest: isTest, draftID: draftID))
    }

    /// 録音と文字起こしを片付けて idle に戻し、画面へ結果を伝える
    private func finish(_ outcome: Outcome) {
        // 移った先が別のプロセスだと、この画面へは戻らないので、ここでも残す
        logOffScreenAudio()
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        offScreenTimer?.invalidate()
        offScreenTimer = nil
        transcriber?.cancel()
        transcriber = nil
        remoteTimer?.invalidate()
        remoteTimer = nil
        // 応答が無い・引き継がれたなどで追うのをやめる録音が、本体アプリに残らないようにする
        if let remoteID { AppRecording.cancel(remoteID) }
        remoteID = nil
        partialText = ""
        baseText = ""
        phase = .idle
        isInstruction = false
        stopWatching()
        // 認識側が先に終わった場合は、録音がまだ続いている
        if webCapture.isCapturing { webCapture.stop() }
        owner?.dictationFinished(outcome)
    }
}
