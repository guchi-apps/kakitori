import AVKit
import CoreMedia
import SwiftUI
import UIKit

/// PiP の小窓。出ている間は、バックグラウンドからマイクを開ける（ios/POC-RESULTS.md）
@MainActor
final class PiPController: NSObject {
    static let shared = PiPController()

    enum Kind: String, CaseIterable, Identifiable {
        /// 動画の再生として出す。PoC で実機の成功を確かめた方式。小窓は画面の端へ寄せて隠せる
        case video
        /// ビデオ通話として、ほぼ高さの無い小窓を出す。実機で録音でき、小窓が見えないことを確認した。標準
        case call
        var id: String { rawValue }
        var label: String { self == .video ? "動画" : "通話（小窓が見えない）" }
    }

    /// 小窓の元になるビュー。画面に載っていないと始められない
    let sourceView = UIView()
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var frameTimer: Timer?

    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    var kind = Kind(rawValue: UserDefaults.standard.string(forKey: "pipKind") ?? "") ?? .call {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "pipKind") }
    }

    private override init() {
        super.init()
        sourceView.backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        sourceView.layer.addSublayer(displayLayer)
    }

    func layout() { displayLayer.frame = sourceView.bounds }

    func start() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            SharedLog.add("pip", "この端末は PiP 非対応")
            return AppRecorder.shared.pictureInPictureFailed("この端末は小窓に対応していないため、待機できません")
        }
        let source: AVPictureInPictureController.ContentSource
        switch kind {
        case .video:
            startFrames()
            source = .init(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        case .call:
            let content = AVPictureInPictureVideoCallViewController()
            content.preferredContentSize = CGSize(width: 300, height: 0.1)
            source = .init(activeVideoCallSourceView: sourceView, contentViewController: content)
        }
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { controller, _ in
            DispatchQueue.main.async {
                if controller.isPictureInPicturePossible, !controller.isPictureInPictureActive {
                    controller.startPictureInPicture()
                }
            }
        }
    }

    func stop() {
        possibleObservation = nil
        frameTimer?.invalidate()
        frameTimer = nil
        let current = controller
        controller = nil
        current?.canStartPictureInPictureAutomaticallyFromInline = false
        current?.stopPictureInPicture()
    }

    // MARK: - 動画の方式で流すコマ

    private func startFrames() {
        frameTimer?.invalidate()
        pushFrame()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushFrame() }
        }
    }

    private func pushFrame() {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        let text = AppRecorder.shared.isRecording ? "kakitori\n● 録音中" : "kakitori\n待機中"
        guard let buffer = Self.makeSampleBuffer(text: text) else { return }
        renderer.enqueue(buffer)
    }

    private static func makeSampleBuffer(text: String) -> CMSampleBuffer? {
        let width = 480, height = 270
        let attributes = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attributes, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            (text as NSString).draw(
                in: CGRect(x: 24, y: 70, width: width - 48, height: height - 100),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.white])
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }
}

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ controller: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

extension PiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        SharedLog.add("pip", "PiP 開始")
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        let ns = error as NSError
        SharedLog.add("pip", "PiP 開始失敗: \(ns.domain) \(ns.code)")
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard PiPController.shared.controller === controller, !controller.isPictureInPictureActive else { return }
                AppRecorder.shared.pictureInPictureFailed("小窓を出せないため、待機を終えました")
            }
        }
    }

    /// 利用者が閉じるか、ほかのアプリの小窓に替わったら、待機も終える（録音中は、その録音が終わってから）。
    /// アプリを前面に戻すと iOS が小窓を閉じるので、そのときは続ける
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        SharedLog.add("pip", "PiP 終了")
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if PiPController.shared.controller === controller,
                   UIApplication.shared.applicationState == .background {
                    AppRecorder.shared.pictureInPictureClosed()
                }
            }
        }
    }
}

/// 小窓の元になるビューを SwiftUI の画面に載せる
struct PiPSourceView: UIViewRepresentable {
    final class Container: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            PiPController.shared.sourceView.frame = bounds
            PiPController.shared.layout()
        }
    }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.addSubview(PiPController.shared.sourceView)
        return container
    }

    func updateUIView(_ uiView: Container, context: Context) {}
}
