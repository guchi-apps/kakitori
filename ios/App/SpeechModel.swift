import Speech

/// 日本語の認識モデル（端末にダウンロードするアセット）の状態。ダウンロードは本体アプリだけで行う。
@MainActor
@Observable
final class SpeechModel {
    enum State: Equatable {
        case checking
        case unsupported
        case notInstalled
        /// 0〜1
        case downloading(Double)
        case installed
        case failed(String)
    }

    private(set) var state = State.checking

    func refresh() async {
        if case .downloading = state { return }
        guard SpeechTranscriber.isAvailable, let locale = await SpeechSetup.supportedLocale() else {
            state = .unsupported
            return
        }
        state = await SpeechSetup.isInstalled(locale) ? .installed : .notInstalled
    }

    func download() async {
        if case .downloading = state { return }
        guard let locale = await SpeechSetup.supportedLocale() else {
            state = .unsupported
            return
        }
        state = .downloading(0)
        do {
            let module = SpeechSetup.makeTranscriber(locale: locale)
            // 用意が済んでいるときは nil が返る
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                let progress = Task {
                    while !Task.isCancelled {
                        state = .downloading(request.progress.fractionCompleted)
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                }
                defer { progress.cancel() }
                try await request.downloadAndInstall()
            }
            state = await SpeechSetup.isInstalled(locale) ? .installed : .notInstalled
            SharedLog.add("app", "認識モデル: \(state == .installed ? "導入済み" : "未導入")")
        } catch {
            state = .failed(error.localizedDescription)
            SharedLog.add("app", "認識モデルのダウンロードに失敗: \(error.localizedDescription)")
        }
    }
}
