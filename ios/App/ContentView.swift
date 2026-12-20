import SwiftUI

struct ContentView: View {
    @State private var logLines: [String] = []
    @State private var talkMode = TalkMode.current
    @State private var speechModel = SpeechModel()
    @State private var polishEnabled = PolishSetting.isEnabled
    @State private var hasAPIKey = false
    @State private var apiKeyInput = ""
    @State private var apiKeyError: String?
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

                polishSection

                Section("権限") {
                    Button("権限をリクエスト（マイク・音声認識）") { Permissions.request() }
                }

                Section {
                    speechModelRow
                } header: {
                    Text("日本語の認識モデル")
                } footer: {
                    Text("文字起こしは端末内だけで行います。モデルが無いとキーボードで音声入力できません")
                }

                Section("キーボードの追加手順") {
                    Text("""
                    1. 上のボタンでマイクと音声認識を許可し、日本語の認識モデルを用意する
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
        .task { await speechModel.refresh() }
        .onChange(of: talkMode) { _, mode in TalkMode.current = mode }
        .onChange(of: polishEnabled) { _, enabled in PolishSetting.isEnabled = enabled }
        .onAppear { hasAPIKey = APIKeyStore.read() != nil }
        .onReceive(refresh) { _ in logLines = SharedLog.lines }
    }

    private var polishSection: some View {
        Section {
            Toggle("話した文を整えて入力", isOn: $polishEnabled)
            LabeledContent("APIキー", value: hasAPIKey ? "保存済み" : "未設定")
            SecureField("新しいキーを貼り付け", text: $apiKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("キーを保存") { saveAPIKey() }
                .disabled(trimmedAPIKey.isEmpty)
            if hasAPIKey {
                Button("キーを削除", role: .destructive) { deleteAPIKey() }
            }
            if let apiKeyError {
                Text(apiKeyError).foregroundStyle(.red)
            }
        } header: {
            Text("整形（Claude API）")
        } footer: {
            Text("オンにすると、認識した文字（音声は送りません）を Anthropic の API へ送り、フィラーの削除・句読点・言い直しの反映をします。API の利用料がかかります。3秒以内に返らないときは、そのまま入力します。")
        }
    }

    private var trimmedAPIKey: String {
        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveAPIKey() {
        let status = APIKeyStore.save(trimmedAPIKey)
        if status == errSecSuccess {
            apiKeyInput = ""
            hasAPIKey = true
            apiKeyError = nil
        } else {
            apiKeyError = "保存できませんでした（status=\(status)）"
        }
    }

    private func deleteAPIKey() {
        let status = APIKeyStore.delete()
        if status == errSecSuccess {
            hasAPIKey = false
            apiKeyError = nil
        } else {
            apiKeyError = "削除できませんでした（status=\(status)）"
        }
    }

    @ViewBuilder
    private var speechModelRow: some View {
        switch speechModel.state {
        case .checking:
            Text("確認中…")
        case .unsupported:
            Text("この端末は日本語の音声認識に対応していません")
        case .notInstalled:
            downloadButton("ダウンロード")
        case .downloading(let fraction):
            ProgressView("ダウンロード中…", value: min(max(fraction, 0), 1))
        case .installed:
            Label("用意できています", systemImage: "checkmark.circle.fill")
        case .failed(let message):
            Text("ダウンロードに失敗しました: \(message)")
            downloadButton("もう一度ダウンロード")
        }
    }

    private func downloadButton(_ title: String) -> some View {
        Button(title) { Task { await speechModel.download() } }
    }
}
