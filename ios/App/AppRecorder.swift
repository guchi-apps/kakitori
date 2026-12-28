import AVFoundation
import Observation
import Speech
import UIKit

/// 本体アプリでの録音（#160・試験中）。前面で待機を始めて PiP の小窓を出しておくと、
/// キーボードの合図で、バックグラウンドからマイクを開いて文字起こしする。マイクは話している間だけ開く。
/// 認識は端末内だけ。本文はログに残さない
@MainActor
@Observable
final class AppRecorder {
    static let shared = AppRecorder()

    private static let limit: TimeInterval = 5 * 60

    private static let autoKey = "appRecordingAuto"

    private static let keepsRecordingSessionKey = "appRecordingKeepsRecordingSession"
    private static let switchFailedKey = "appRecordingSwitchFailed"

    /// Bluetooth は音楽用の接続（A2DP）だけを許可する。通話用（HFP）を許すと、待機しているだけで
    /// 車やイヤホンが通話モードになる（#221）。Bluetooth のマイクは使わない
    private static let recordingOptions: AVAudioSession.CategoryOptions =
        [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]

    private(set) var isStandingBy = false
    private(set) var isRecording = false
    private(set) var message: String?

    /// 待機中も録音用のセッションのままにする（#263 より前の動き）。
    /// オフなら待機中は再生用にして、ほかのアプリの音が通話のような音にならないようにする
    var keepsRecordingSession = UserDefaults.standard.bool(forKey: keepsRecordingSessionKey) {
        didSet {
            guard keepsRecordingSession != oldValue else { return }
            UserDefaults.standard.set(keepsRecordingSession, forKey: Self.keepsRecordingSessionKey)
            switchFailed = false
            // 録音中なら、終わって待機に戻るときに反映される
            guard isStandingBy, !isRecording else { return }
            do {
                try configureStandbySession()
            } catch {
                stopStandby()
                message = "設定を変えられず、待機を終えました"
            }
        }
    }

    /// 録音用に切り替えられず、待機を終えたことがある。次に録音できるか、設定を変えるまで残す
    private(set) var switchFailed = UserDefaults.standard.bool(forKey: switchFailedKey) {
        didSet { UserDefaults.standard.set(switchFailed, forKey: Self.switchFailedKey) }
    }

    @ObservationIgnored private var keepAlive: AVAudioEngine?
    @ObservationIgnored private var microphone: AVAudioEngine?
    /// この録音で、音声の経路が変わってマイクを開き直した回数
    @ObservationIgnored private var reopenCount = 0
    /// 録音中に小窓が閉じた（#264）。新しくマイクは開けないが、開いているマイクは使い続け、
    /// 文を渡し終えてから待機を終える
    @ObservationIgnored private var endsAfterRecording = false
    /// 録音用のセッション（ほかのアプリの音量を下げる）に切り替えていて、待機用へ戻す必要があるか
    @ObservationIgnored private var needsRestore = false
    /// 割り込み（電話など）の最中。終了の通知は届かないことがあるので、録音できたときと前面に戻ったときにも消す
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var transcriber: Transcriber?
    @ObservationIgnored private var state: AppRecording.State?
    @ObservationIgnored private var heartbeat: Timer?
    @ObservationIgnored private var limitTimer: Timer?
    @ObservationIgnored private var finalizeTimer: Timer?
    @ObservationIgnored private var savedAt = Date.distantPast
    // 移っている間も声が届いているかの記録。5 秒ごとに、受け取った長さ・音の大きさ・認識の文字数を残す
    @ObservationIgnored private var meter: Timer?
    @ObservationIgnored private var heardSamples = 0
    @ObservationIgnored private var peakLevel: Float = 0
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private init() {
        observe(.start)
        observe(.stop)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated { self?.interrupted(began: type == .began) }
        }
        // イヤホンの抜き差しなどで経路が変わると、エンジンは止まる
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            let changed = (note.object as? AVAudioEngine).map(ObjectIdentifier.init)
            // 通知の中ではエンジンを作り直さない。経路が落ち着くのも少し待つ
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { self?.configurationChanged(changed) }
            }
        }
    }

    private func observe(_ signal: AppRecording.Signal) {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, name, _, _ in
                guard let name = name?.rawValue else { return }
                let isStart = name as String == AppRecording.Signal.start.name as String
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if isStart { AppRecorder.shared.startRecording() } else { AppRecorder.shared.stopRecording() }
                    }
                }
            },
            signal.name, nil, .deliverImmediately)
    }

    // MARK: - 待機

    /// 一度「待機を始める」を押したら、アプリを開くたびに待機する。「待機を終える」でやめる
    func resumeStandbyIfWanted() {
        // 割り込みの終了が届かず、録音用のまま残っていたら、ここで待機用へ戻す
        isInterrupted = false
        if isStandingBy, !isRecording { restoreStandbySession() }
        if UserDefaults.standard.bool(forKey: Self.autoKey) { startStandby() }
        // 録音中に小窓が閉じていたら、前面にいる間に出し直して待機を続ける
        guard endsAfterRecording else { return }
        endsAfterRecording = false
        if !isRecording { restoreStandbySession() }
        guard isStandingBy else { return }
        PiPController.shared.stop()
        PiPController.shared.start()
    }

    /// 「待機を終える」ボタン
    func turnOff() {
        UserDefaults.standard.set(false, forKey: Self.autoKey)
        AppRecording.isWanted = false
        stopStandby()
    }

    /// 前面で呼ぶこと（PiP は前面からしか始められない）
    func startStandby() {
        guard !isStandingBy else { return }
        message = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try configureStandbySession()
            try session.setActive(true)
            try startKeepAlive()
        } catch {
            message = "待機を始められませんでした"
            return SharedLog.add("app", "待機を始められない: \(error.localizedDescription)")
        }
        isStandingBy = true
        UserDefaults.standard.set(true, forKey: Self.autoKey)
        AppRecording.isWanted = true
        AppRecording.beat()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in AppRecording.beat() }
        SharedLog.add("app", "待機を開始")
        PiPController.shared.start()
    }

    /// 小窓が出ないとバックグラウンドでマイクを開けないので、待機をやめる。キーボードは自分で録音する方式に戻る
    func pictureInPictureFailed(_ reason: String) {
        guard isStandingBy else { return }
        // 開いても待機できないので、キーボードに「開くと直ります」と出させない
        AppRecording.isWanted = false
        pictureInPictureClosed()
        message = reason
    }

    /// 背面で小窓が閉じた。利用者が閉じたときのほか、YouTube などの小窓に替わったときにも来る
    func pictureInPictureClosed() {
        guard isStandingBy else { return }
        guard state != nil else { return stopStandby() }
        SharedLog.add("app", "録音中に小窓が閉じた。録音が終わるまで続ける")
        endsAfterRecording = true
    }

    func stopStandby() {
        guard isStandingBy else { return }
        // このあとセッションを止めるので、待機用への開き直しは要らない
        needsRestore = false
        isInterrupted = false
        endsAfterRecording = false
        // 確定を待っている間も、受け渡しを終えてから止める
        if state != nil { finish(text: state?.text ?? "", notice: "本体アプリの待機を終えました") }
        isStandingBy = false
        heartbeat?.invalidate()
        heartbeat = nil
        AppRecording.stopBeating()
        keepAlive?.stop()
        keepAlive = nil
        PiPController.shared.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        SharedLog.add("app", "待機を終了")
    }

    /// 録音用のままだと、待機しているだけでほかのアプリの音が通話のような音になる（#263。推定）ので、
    /// 待機中は再生用にする。背面のまま録音用へ切り替えてマイクを開けるかは、実機で未確認
    private func configureStandbySession() throws {
        if keepsRecordingSession {
            try configureRecordingSession(ducking: false)
        } else {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: .mixWithOthers)
        }
    }

    private func configureRecordingSession(ducking: Bool) throws {
        let options = ducking ? Self.recordingOptions.union(.duckOthers) : Self.recordingOptions
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: options)
    }

    /// 録音用に切り替える。音量を下げられないだけなら、下げずに録音する
    private func activateRecordingSession() throws {
        needsRestore = true
        let session = AVAudioSession.sharedInstance()
        do {
            try configureRecordingSession(ducking: true)
            // 音量が下がるのはセッションを有効にしたときなので、有効なままでも呼び直す
            try session.setActive(true)
        } catch {
            let ns = error as NSError
            SharedLog.add("app", "ほかの音量を下げて録音用に切り替えられない: \(ns.domain) \(ns.code)")
            try configureRecordingSession(ducking: false)
            try session.setActive(true)
        }
    }

    /// 下げた音量は、セッションを一度止めないと戻らないことがあるので、止めてから待機の設定で開き直す
    private func restoreStandbySession() {
        // 小窓が無いと、背面で開き直せずに確定の前に待機が落ちるおそれがある。このあと待機を終えるので、そこで戻る
        guard needsRestore, !isInterrupted, !endsAfterRecording else { return }
        needsRestore = false
        keepAlive?.stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            try configureStandbySession()
            try session.setActive(true)
            try startKeepAlive()
        } catch {
            let ns = error as NSError
            SharedLog.add("app", "録音後に待機へ戻れない: \(ns.domain) \(ns.code)")
            stopStandby()
            message = "録音のあと、待機に戻れませんでした"
        }
    }

    /// 無音を鳴らし続けて、バックグラウンドでもアプリを動かしておく
    private func startKeepAlive() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData?[0].update(repeating: 0, count: Int(buffer.frameLength))
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        keepAlive = engine
    }

    private func interrupted(began: Bool) {
        guard isStandingBy else { return }
        SharedLog.add("app", "音声の割り込み: \(began ? "開始" : "終了")")
        if began {
            // 割り込み中はセッションを開き直せない。待機用の設定は、割り込みが終わってから戻す
            isInterrupted = true
            if isRecording { finishRecording() }
        } else {
            isInterrupted = false
            do {
                // 割り込みの間に始まった録音があれば、マイクを使えるままにする
                if isRecording { try activateRecordingSession() } else {
                    try configureStandbySession()
                    try AVAudioSession.sharedInstance().setActive(true)
                    needsRestore = false
                }
                keepAlive?.stop()
                try startKeepAlive()
            } catch {
                stopStandby()
                message = "割り込みのあと、待機に戻れませんでした"
            }
        }
    }

    private func configurationChanged(_ changed: ObjectIdentifier?) {
        guard isStandingBy, let changed else { return }
        if let engine = keepAlive, ObjectIdentifier(engine) == changed, !engine.isRunning {
            SharedLog.add("app", "音声の経路が変わったため、待機の再生を作り直す")
            do {
                try startKeepAlive()
            } catch {
                stopStandby()
                message = "音声の経路が変わり、待機を続けられませんでした"
            }
        } else if let engine = microphone, ObjectIdentifier(engine) == changed, !engine.isRunning,
                  let transcriber {
            SharedLog.add("app", "音声の経路が変わったため、マイクを開き直す")
            engine.inputNode.removeTap(onBus: 0)
            microphone = nil
            do {
                // 開き直しのたびに経路が変わる場合に、繰り返し続けない
                reopenCount += 1
                guard reopenCount <= 5 else { throw Transcriber.Failure.audioFormat }
                try openMicrophone(for: transcriber)
            } catch {
                finish(text: state?.text ?? "", notice: "音声の経路が変わり、録音を続けられませんでした")
            }
        }
    }

    // MARK: - 録音

    private func openMicrophone(for transcriber: Transcriber) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw Transcriber.Failure.audioFormat
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat,
                         block: Self.tap(converter: converter) { [weak transcriber] data, level in
                             let recorder = AppRecorder.shared
                             guard recorder.transcriber === transcriber else { return }
                             transcriber?.append(data)
                             recorder.heardSamples += data.count / 2
                             recorder.peakLevel = max(recorder.peakLevel, level)
                             recorder.state?.level = level
                             if Date().timeIntervalSince(recorder.savedAt) > 0.04 { recorder.publish() }
                         })
        try engine.start()
        microphone = engine
    }

    func startRecording() {
        guard isStandingBy, let id = AppRecording.takeStartRequest() else { return }
        // 前の録音が残っていたら（確定待ちや、キーボードが追えなくなったもの）、途中結果で締める
        if state != nil { finish(text: state?.text ?? "", notice: nil) }
        // 小窓が閉じていれば、いまので待機も終わっている
        guard isStandingBy else { return }
        state = AppRecording.State(id: id, phase: .recording)

        let transcriber = Transcriber(sourceFormat: format)
        transcriber.onText = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.state?.text = text
            self.publish()
        }
        transcriber.onFinished = { [weak self, weak transcriber] text in
            guard let self, self.transcriber === transcriber else { return }
            self.finish(text: text, notice: nil)
        }
        transcriber.onFailed = { [weak self, weak transcriber] error in
            guard let self, self.transcriber === transcriber else { return }
            SharedLog.add("app", "音声認識エラー: \(error)")
            self.finish(text: self.state?.text ?? "", notice: Transcriber.notice(for: error))
        }
        self.transcriber = transcriber
        transcriber.start()

        reopenCount = 0
        do {
            try activateRecordingSession()
            try openMicrophone(for: transcriber)
        } catch {
            let ns = error as NSError
            SharedLog.add("app", "マイクを開けない: \(ns.domain) \(ns.code) 待機中も録音用=\(keepsRecordingSession)")
            return microphoneFailed()
        }
        switchFailed = false
        isInterrupted = false
        isRecording = true
        (heardSamples, peakLevel) = (0, 0)
        meter = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAudio() }
        }
        limitTimer = Timer.scheduledTimer(withTimeInterval: Self.limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishRecording() }
        }
        SharedLog.add("app", "✅ 録音開始 pip=\(PiPController.shared.isActive)")
        publish()
    }

    /// 待機中を再生用にしているときは、続けて失敗しないように待機を終える。
    /// 次の録音は、キーボードが自分で録音する方式になる
    private func microphoneFailed() {
        guard !keepsRecordingSession else {
            return finish(text: "", notice: "本体アプリでマイクを開けませんでした")
        }
        // 待機を終えるので、待機用へ開き直さない
        needsRestore = false
        finish(text: "", notice: "マイクを開けず、待機を終えました。もう一度押すとキーボードで録音します")
        switchFailed = true
        stopStandby()
    }

    /// キーボードの停止ボタン
    func stopRecording() {
        guard isRecording, state?.id == AppRecording.stopID else { return }
        finishRecording()
    }

    /// マイクを閉じて、確定した結果を待つ
    private func finishRecording() {
        closeMicrophone()
        // 音量を戻せずに待機が終わったときは、もう渡し終えている
        guard state != nil else { return }
        state?.phase = .finalizing
        publish()
        transcriber?.finish()
        finalizeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.finish(text: self.state?.text ?? "", notice: nil)
            }
        }
    }

    private func closeMicrophone() {
        limitTimer?.invalidate()
        limitTimer = nil
        if meter != nil { logAudio() }
        meter?.invalidate()
        meter = nil
        microphone?.inputNode.removeTap(onBus: 0)
        microphone?.stop()
        microphone = nil
        isRecording = false
        restoreStandbySession()
    }

    private func finish(text: String, notice: String?) {
        closeMicrophone()
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        transcriber?.cancel()
        transcriber = nil
        state?.phase = .done
        state?.text = text
        if let notice { state?.notice = notice }
        publish()
        state = nil
        SharedLog.add("app", "録音終了（\(text.count)文字）")
        if endsAfterRecording { stopStandby() }
    }

    /// 小窓が閉じた後に iOS がマイクを止めたら、録音中の表示のまま声が抜け続けないように終える。
    /// 静かな部屋でも普通は完全なゼロにはならない
    private func checkAudio() {
        let isSilent = peakLevel == 0
        logAudio()
        guard endsAfterRecording, isSilent else { return }
        SharedLog.add("app", "小窓が閉じた後、音声が届かないため終える")
        state?.notice = "ほかの小窓に替わり、録音が止まりました"
        finishRecording()
    }

    /// 本文は残さない
    private func logAudio() {
        let place = UIApplication.shared.applicationState == .active ? "前面" : "背面"
        SharedLog.add("app", String(format: "音声 %.1f秒 rms最大=%.3f 認識%d文字（%@ pip=%@）",
                                    Double(heardSamples) / format.sampleRate, peakLevel, state?.text.count ?? 0,
                                    place, PiPController.shared.isActive ? "true" : "false"))
        (heardSamples, peakLevel) = (0, 0)
    }

    private func publish() {
        guard let state else { return }
        savedAt = Date()
        AppRecording.save(state)
        AppRecording.Signal.update.post()
    }

    /// オーディオのスレッドで 16 kHz の Int16 にして、main へ渡す
    private nonisolated static func tap(
        converter: AVAudioConverter, deliver: @escaping @MainActor (Data, Float) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let target = converter.outputFormat
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
            let count = Int(output.frameLength)
            var energy: Float = 0
            for i in 0..<count {
                let value = Float(samples[i]) / 32768
                energy += value * value
            }
            let data = Data(bytes: samples, count: count * 2)
            let level = (energy / Float(count)).squareRoot()
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(data, level) } }
        }
    }
}
