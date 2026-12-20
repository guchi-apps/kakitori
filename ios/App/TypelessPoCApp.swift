import SwiftUI

@main
struct TypelessPoCApp: App {
    @StateObject private var audio = AudioController.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(audio)
                .onOpenURL { url in handle(url) }
        }
    }

    /// キーボードの「アプリ経由」ボタンから、アプリが止まっているときに typelesspoc://activate?record=1 で開かれる
    private func handle(_ url: URL) {
        guard url.scheme == PoC.urlScheme, url.host == "activate" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let record = items.contains { $0.name == "record" && $0.value == "1" }
        SharedLog.add("app", "キーボードから起動 record=\(record)")

        audio.startStandby()
        if record { audio.startRecording(trigger: "起動URL") }
        // 元のアプリへの自動戻りは実機で失敗した（戻り先が記録されない）ため入れていない。手で戻る。
    }
}
