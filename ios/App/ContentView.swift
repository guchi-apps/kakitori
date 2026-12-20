import SwiftUI

struct ContentView: View {
    @State private var logLines: [String] = []
    @State private var talkMode = TalkMode.current
    private let refresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("話し方", selection: $talkMode) {
                        Text("タップで開始・停止").tag(TalkMode.tap)
                        Text("長押しで話す").tag(TalkMode.hold)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("話し方")
                } footer: {
                    Text("キーボードを次に開いたときから反映されます")
                }

                Section("権限") {
                    Button("権限をリクエスト（マイク・音声認識）") { Permissions.request() }
                }

                Section("キーボードの追加手順") {
                    Text("""
                    1. 上のボタンでマイクと音声認識を許可する
                    2. 設定 > 一般 > キーボード > キーボード > 新しいキーボードを追加 で kakitori を追加し、フルアクセスをオン
                    3. 別のアプリ（メモなど）で kakitori キーボードに切り替え、「話す」ボタンで録音する（使い方は上の「話し方」で選ぶ）
                    このアプリを開いておく必要はありません（録音はキーボード内で行います）
                    """)
                    .font(.footnote)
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
            .navigationTitle("kakitori")
        }
        .onChange(of: talkMode) { _, mode in TalkMode.current = mode }
        .onReceive(refresh) { _ in logLines = SharedLog.lines }
    }
}
