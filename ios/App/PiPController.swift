import AVKit
import CoreMedia
import SwiftUI
import UIKit

/// PiP（ピクチャーインピクチャー）の小窓を出しておくための仕組み。
/// 小窓には状態の文字を描いたフレームを AVSampleBufferDisplayLayer で流し続ける。
/// 「PiP が出ている間はバックグラウンドからマイクを開ける」かを確かめるための検証用。
final class PiPController: NSObject {
    static let shared = PiPController()

    let displayLayer = AVSampleBufferDisplayLayer()
    /// 小窓に描く文字（main スレッドから呼ぶ）
    var statusText: () -> String = { "TypelessPoC" }

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var frameTimer: Timer?
    private var wantsActive = false

    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    /// 画面に displayLayer が載ったあとに呼ぶ
    func setUpIfNeeded() {
        guard controller == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            SharedLog.add("pip", "❌ この端末は PiP 非対応")
            return
        }
        displayLayer.videoGravity = .resizeAspect
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.requiresLinearPlayback = true
        // ホームに戻ったときに自動で小窓へ移るのは、PiP 方式で待機している間だけ（start() で有効にする）
        c.canStartPictureInPictureAutomaticallyFromInline = false
        controller = c
        possibleObservation = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] c, _ in
            DispatchQueue.main.async {
                SharedLog.add("pip", "PiP 可能=\(c.isPictureInPicturePossible)")
                self?.startIfWanted()
            }
        }
        startFrames()
        SharedLog.add("pip", "PiP の準備完了")
    }

    /// 待機開始時に呼ぶ（フォアグラウンド・ユーザー操作の中で呼ぶこと）
    func start() {
        wantsActive = true
        setUpIfNeeded()
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        startIfWanted()
    }

    func stop() {
        wantsActive = false
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.stopPictureInPicture()
    }

    private func startIfWanted() {
        guard wantsActive, let c = controller, c.isPictureInPicturePossible,
              !c.isPictureInPictureActive else { return }
        c.startPictureInPicture()
    }

    // MARK: - フレーム

    private func startFrames() {
        frameTimer?.invalidate()
        pushFrame()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pushFrame()
        }
    }

    private func pushFrame() {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        guard let buffer = Self.makeSampleBuffer(text: statusText()) else { return }
        renderer.enqueue(buffer)
    }

    private static func makeSampleBuffer(text: String) -> CMSampleBuffer? {
        let width = 480, height = 270
        let attrs = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attrs, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // UIKit の座標系（左上原点）に合わせる
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            let font: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.white]
            (text as NSString).draw(
                in: CGRect(x: 24, y: 70, width: width - 48, height: height - 100), withAttributes: font)
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }
}

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        // ライブ配信扱い（シークバーを出さない）
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension PiPController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        SharedLog.add("pip", "✅ PiP 開始")
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        let ns = error as NSError
        SharedLog.add("pip", "❌ PiP 開始失敗: \(ns.domain) \(ns.code) \(ns.localizedDescription)")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        SharedLog.add("pip", "PiP 終了")
    }
}

/// displayLayer を画面に載せるための SwiftUI ビュー（PiP は画面上のレイヤーからしか始められない）
struct PiPHostView: UIViewRepresentable {
    final class HostView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            layer.addSublayer(PiPController.shared.displayLayer)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            PiPController.shared.displayLayer.frame = bounds
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        DispatchQueue.main.async { PiPController.shared.setUpIfNeeded() }
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {}
}
