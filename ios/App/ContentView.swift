import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var audio: AudioController
    @State private var logLines: [String] = []
    private let refresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            List {
                Section("準備") {
                    Button("権限をリクエスト（マイク・音声認識）") { audio.requestPermissions() }
                    Text("""
                    1. 上のボタンでマイクと音声認識を許可する
                    2. 設定 > 一般 > キーボード > キーボード > 新しいキーボードを追加 で TypelessPoC を追加し、フルアクセスをオン
                    3. 別のアプリ（メモなど）で TypelessPoC キーボードに切り替え、「🎙 話す」で録音 → もう一度押して停止
                    このアプリを開いておく必要はありません（録音はキーボード内で行います）
                    """)
                    .font(.footnote)
                }

                Section("予備: アプリ経由で録音する（キーボードの「アプリ経由」ボタン用）") {
                    Text(audio.state.label)
                    Picker("待機方式", selection: $audio.mode) {
                        ForEach(StandbyMode.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(audio.state != .notRunning && audio.state != .error)
                    Button("待機を開始") { audio.startStandby() }
                    Button("待機を停止", role: .destructive) { audio.stopStandby() }
                    PiPHostView().frame(height: 120)
                }

                Section("ログ") {
                    Button("ログを消去") { SharedLog.clear() }
                }

                Section("ログ（新しい順）") {
                    ForEach(Array(logLines.reversed().enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 11, design: .monospaced))
                    }
                }
            }
            .navigationTitle("TypelessPoC")
        }
        .onReceive(refresh) { _ in logLines = SharedLog.lines }
    }
}
