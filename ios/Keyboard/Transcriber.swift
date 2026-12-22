import AVFoundation
import Speech

/// 録音 1 回分の文字起こし。SpeechAnalyzer + SpeechTranscriber で端末内だけで処理する。
/// 認識モデルのダウンロードはしない（本体アプリで用意する）。
@MainActor
final class Transcriber {
    enum Failure: Error {
        case unsupported
        case modelMissing
        case audioFormat

        var notice: String {
            switch self {
            case .unsupported: return "この端末は日本語の音声認識に対応していません"
            case .modelMissing: return "kakitori アプリで日本語の認識モデルをダウンロードしてください"
            case .audioFormat: return "音声認識を開始できませんでした"
            }
        }
    }

    /// 失敗の理由を利用者に伝える文
    static func notice(for error: Error) -> String {
        if let failure = error as? Failure { return failure.notice }
        // 同時に動かせる認識の数の上限（Maximum number of recognizers reached）
        if (error as? SFSpeechError)?.code == .insufficientResources {
            return "前の音声認識が終わっていません。少し待ってから話してください"
        }
        return "音声認識でエラーが起きました"
    }

    /// 途中経過。確定した部分に、まだ変わりうる部分をつなげた全文
    var onText: ((String) -> Void)?
    /// `finish()` のあと、最後まで認識できたときの全文
    var onFinished: ((String) -> Void)?
    var onFailed: ((Error) -> Void)?

    private let sourceFormat: AVAudioFormat
    private let audio: AsyncStream<Data>
    private let audioInput: AsyncStream<Data>.Continuation
    private var task: Task<Void, Never>?
    private var finalized = ""

    /// - Parameter sourceFormat: `append` で渡す PCM の形式（モノラル・Int16）
    init(sourceFormat: AVAudioFormat) {
        self.sourceFormat = sourceFormat
        (audio, audioInput) = AsyncStream.makeStream(of: Data.self)
    }

    /// 準備には少し時間がかかる。その間に `append` された音声は溜めておき、捨てない
    func start() {
        task = Task { [weak self] in
            do {
                guard let text = try await self?.run(), !Task.isCancelled else { return }
                self?.onFinished?(text)
            } catch {
                guard !Task.isCancelled else { return }
                self?.onFailed?(error)
            }
        }
    }

    func append(_ data: Data) {
        audioInput.yield(data)
    }

    /// 音声の終わり。残りを認識してから `onFinished` を呼ぶ
    func finish() {
        audioInput.finish()
    }

    /// 中止する。以後コールバックは呼ばない
    func cancel() {
        task?.cancel()
        audioInput.finish()
    }

    private func run() async throws -> String {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechSetup.supportedLocale() else {
            throw Failure.unsupported
        }
        guard await SpeechSetup.isInstalled(locale) else { throw Failure.modelMissing }

        let module = SpeechSetup.makeTranscriber(locale: locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let converter = AVAudioConverter(from: sourceFormat, to: format) else {
            throw Failure.audioFormat
        }
        converter.primeMethod = .none

        let analyzer = SpeechAnalyzer(modules: [module])
        let (inputs, builder) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let results = Task { [weak self] in
            do {
                for try await result in module.results {
                    self?.receive(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                // 認識側が先に失敗したら、録音の終わりを待たずに抜ける
                self?.audioInput.finish()
                throw error
            }
        }
        do {
            try await analyzer.start(inputSequence: inputs)
            for await data in audio {
                if Task.isCancelled { break }
                if let buffer = convert(data, with: converter) {
                    builder.yield(AnalyzerInput(buffer: buffer))
                }
            }
            builder.finish()
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await results.value
        } catch {
            builder.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return finalized
    }

    private func receive(_ text: String, isFinal: Bool) {
        guard task?.isCancelled == false else { return }
        if isFinal {
            finalized += text
            onText?(finalized)
        } else {
            onText?(finalized + text)
        }
    }

    /// Int16 の生データを、認識が求める形式のバッファにする
    private func convert(_ data: Data, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frames) else { return nil }
        source.frameLength = frames
        data.withUnsafeBytes { raw in
            source.int16ChannelData![0].update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: Int(frames))
        }
        let target = converter.outputFormat
        if target == sourceFormat { return source }

        let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / sourceFormat.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return source
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
