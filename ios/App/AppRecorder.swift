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

    private(set) var isStandingBy = false
    private(set) var isRecording = false
    private(set) var message: String?

    @ObservationIgnored private var keepAlive: AVAudioEngine?
    @ObservationIgnored private var microphone: AVAudioEngine?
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
        if UserDefaults.standard.bool(forKey: Self.autoKey) { startStandby() }
    }

    /// 「待機を終える」ボタン
    func turnOff() {
        UserDefaults.standard.set(false, forKey: Self.autoKey)
        stopStandby()
    }

    /// 前面で呼ぶこと（PiP は前面からしか始められない）
    func startStandby() {
        guard !isStandingBy else { return }
        message = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            try startKeepAlive()
        } catch {
            message = "待機を始められませんでした"
            return SharedLog.add("app", "待機を始められない: \(error.localizedDescription)")
        }
        isStandingBy = true
        UserDefaults.standard.set(true, forKey: Self.autoKey)
        AppRecording.beat()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in AppRecording.beat() }
        PiPController.shared.start()
        SharedLog.add("app", "待機を開始")
    }

    func stopStandby() {
        guard isStandingBy else { return }
        if isRecording { finish(text: state?.text ?? "", notice: "本体アプリの待機を終えました") }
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
            if isRecording { finishRecording() }
        } else {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                keepAlive?.stop()
                try startKeepAlive()
            } catch {
                stopStandby()
                message = "割り込みのあと、待機に戻れませんでした"
            }
        }
    }

    // MARK: - 録音

    func startRecording() {
        guard isStandingBy, !isRecording, let id = AppRecording.requestedID else { return }
        // 前の録音の確定を待っていたら、途中結果で締める
        if state != nil { finish(text: state?.text ?? "", notice: nil) }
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

        do {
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
        } catch {
            let ns = error as NSError
            SharedLog.add("app", "マイクを開けない: \(ns.domain) \(ns.code)")
            return finish(text: "", notice: "本体アプリでマイクを開けませんでした")
        }
        isRecording = true
        (heardSamples, peakLevel) = (0, 0)
        meter = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.logAudio() }
        }
        limitTimer = Timer.scheduledTimer(withTimeInterval: Self.limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishRecording() }
        }
        SharedLog.add("app", "✅ 録音開始 pip=\(PiPController.shared.isActive)")
        publish()
    }

    /// キーボードの停止ボタン
    func stopRecording() {
        guard isRecording, state?.id == AppRecording.requestedID else { return }
        finishRecording()
    }

    /// マイクを閉じて、確定した結果を待つ
    private func finishRecording() {
        closeMicrophone()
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
    }

    private func finish(text: String, notice: String?) {
        closeMicrophone()
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        transcriber?.cancel()
        transcriber = nil
        state?.phase = .done
        state?.text = text
        state?.notice = notice
        publish()
        state = nil
        SharedLog.add("app", "録音終了（\(text.count)文字）")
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
