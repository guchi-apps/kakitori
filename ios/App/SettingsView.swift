import Combine
import Security
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var confirmingDeleteAll = false

    var body: some View {
        @Bindable var state = state
        ThemedScreen {
            ScreenHeader(title: "設定")
        } content: {
            SectionTitle("話し方")
            CapsulePicker(selection: $state.talkMode,
                          options: [(.tap, "タップで開始・停止"), (.hold, "長押しで話す")])
                .card(padding: 12)
            SectionNote("キーボードを次に開いたときから反映されます")

            SectionTitle("かな入力")
            CardRow(title: "ライブ変換", divider: false) {
                Toggle("", isOn: $state.liveConversionEnabled).labelsHidden().tint(Theme.accent)
            }
            .card(padding: 2)
            SectionNote("打っている途中から漢字に変換して出し、長く打つと前の文節から自動で確定します。変換は端末内だけで行います")
            VStack(alignment: .leading, spacing: 8) {
                Text("前の文に合わせる（試験中）").font(Theme.font(.body))
                CapsulePicker(selection: $state.neuralKanaModel,
                              options: [(.off, "オフ"), (.xsmall, "xsmall"), (.small, "small")])
                if let stopped = state.stoppedNeuralKanaModel, stopped == state.neuralKanaModel {
                    Text("\(stopped.rawValue) は読み込みの途中で止まったため、今は使わず辞書だけで変換しています。もう一度試すときは、上の \(stopped.rawValue) を押し直してください")
                        .font(Theme.font(.footnote))
                        .foregroundStyle(Theme.danger)
                }
            }
            .card(padding: 12)
            SectionNote("カーソルの前の文を使って漢字を選びます。端末内だけで行い、外へは送りません。small の方が正確で、メモリを多く使います。キーボードが落ちるときはオフにしてください。読み込みの途中で止まった方は、選び直すまで使いません")

            SectionTitle("移動中も録音")
            NavigationLink {
                AppRecordingView()
            } label: {
                CardRow(title: "本体アプリで録音する", divider: false) { Text("試験中 ›") }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .card(padding: 2)

            SectionTitle("単語帳")
            NavigationLink {
                DictionaryView()
            } label: {
                CardRow(title: "よく使う単語", divider: false) { Text("\(state.words.count + state.autoWords.count)語 ›") }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .card(padding: 2)
            SectionNote("話して入力した文によく出る固有名詞を自動で登録し、音声入力の表記を直すのに使います。新しい単語が自動で増えるのは、整形がオンで AI の準備（API キーか ChatGPT のログイン）ができているときだけです。間違っているものは削除してください。整形がオフのときに直るのは、「聞き取られ方」を書いた単語だけです")

            SectionTitle("整形")
            VStack(spacing: 0) {
                CardRow(title: "話した文を整えて入力", divider: false) {
                    Toggle("", isOn: $state.polishEnabled).labelsHidden().tint(Theme.accent)
                }
                Button { state.tab = .ai } label: {
                    CardRow(title: "使う AI") { Text(state.aiProvider == .claude ? "Claude API ›" : "ChatGPT ›") }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                CardRow(title: "話しながら直す") {
                    Toggle("", isOn: $state.livePolishEnabled).labelsHidden().tint(Theme.accent)
                }
                .disabled(!state.polishEnabled)
                .opacity(state.polishEnabled ? 1 : 0.5)
                NavigationLink {
                    APIKeyView()
                } label: {
                    CardRow(title: "Claude の APIキー") { Text(state.hasAPIKey ? "保存済み ›" : "未設定 ›") }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .card(padding: 2)
            SectionNote("オンにすると、認識した文字と単語帳の単語（自動で登録した単語を含みます。音声は送りません）を 「AI」で選んだ提供元（Anthropic か OpenAI）の API へ送り、フィラーの削除・句読点・言い直しの反映をします。Claude では API の利用料がかかり、ChatGPT ではプランの利用枠を使います。本体アプリは、履歴によく出るカタカナ語と英字の語も送り、固有名詞かを判定して単語帳へ自動で登録します（ホームの案内を確認した後）。文の長さに応じた時間（Claude は3〜15秒、ChatGPT は6〜40秒）内に返らないときは、そのまま入力します。\n「話しながら直す」をオンにすると、録音中も話の切れ目ごとに文字を送り、キーボードの帯に直した文を出します。送る回数が増えるので、利用料や使う枠も増えます。\nキーボードで文を選んで「声で指示」を使うと、選んだ文（手で打った文も含みます）・話した指示や質問・単語帳の単語を同じ提供元の API へ送ります。2文以上を選んだときは全文がキーボードに届かないため、選んだ後に「コピー」した文を読み、選択と合うときだけ送ります。質問には答えを帯に出し、直した文は「置き換える」を押すと入力欄に入ります。使わない限り、選んだ文は送りません。\n単語帳の「キーボードの登録」に入れた内容は、単語帳の単語としては送りません。")

            SectionTitle("履歴")
            VStack(spacing: 0) {
                CardRow(title: "入力した文を残す", divider: false) {
                    Toggle("", isOn: $state.historyEnabled).labelsHidden().tint(Theme.accent)
                }
                Button {
                    confirmingDeleteAll = true
                } label: {
                    VStack(spacing: 0) {
                        Theme.line.frame(height: 1)
                        Text("履歴をすべて削除")
                            .foregroundStyle(Theme.danger)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(.rect)
                    }
                }
                .buttonStyle(.plain)
                .disabled(state.entries.isEmpty && !state.hasTypedWords)
                .opacity(state.entries.isEmpty && !state.hasTypedWords ? 0.5 : 1)
            }
            .card(padding: 2)
            SectionNote("この iPhone の中だけに、新しい\(InputHistory.limit)件まで残します。話したまま入力していない文も「未入力」として残り、キーボードで破棄すると消えます（コピーした文は残ります）。手で打った文は残さず、単語帳の候補に使う語と回数だけを持ちます。オフにすると語と回数は消え、ホームの文字数と回数だけを数えます。直前に音声で入力した文は、この設定に関係なく、キーボードの「コピー」用に10分間だけ持ちます（過ぎた分は次にキーボードを開いたときに消します）。")

            SectionTitle("準備")
            VStack(spacing: 0) {
                CardRow(title: "マイク・音声認識", divider: false) {
                    if state.micGranted && state.speechGranted {
                        Text("許可済み")
                    } else {
                        Button("許可する") { state.requestPermissions() }.buttonStyle(AccentButtonStyle())
                    }
                }
                CardRow(title: "日本語の認識モデル") { SpeechModelStatus(model: state.speechModel) }
                NavigationLink { SetupGuideView() } label: {
                    CardRow(title: "キーボードの追加手順") { Text("›") }.contentShape(.rect)
                }
                .buttonStyle(.plain)
                NavigationLink { LogView() } label: {
                    CardRow(title: "ログ") { Text("›") }.contentShape(.rect)
                }
                .buttonStyle(.plain)
                NavigationLink { LicenseView() } label: {
                    CardRow(title: "ライセンス") { Text("›") }.contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .card(padding: 2)
            SectionNote("文字起こしは端末内だけで行います。モデルが無いとキーボードで音声入力できません")

            Text("kakitori \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(Theme.font(.footnote))
                .foregroundStyle(Theme.subtext)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
        }
        // 試し書きでキーボードが止めた分は、前面に戻らなくてもここで反映する
        .onAppear { state.refreshStatus() }
        .confirmationDialog("履歴をすべて削除しますか？", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) { state.deleteAllHistory() }
        } message: {
            Text("\(state.entries.count)件の文と、手で打った語の記録を消します。元に戻せません。ホームの文字数と回数は残ります。")
        }
    }
}

/// 選択肢を横に並べて 1 つを選ぶ
struct CapsulePicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    /// 選んでいる項目の面と文字の色
    var fill: (Value) -> Color = { _ in Theme.accent }
    var onFill: (Value) -> Color = { _ in Theme.onAccent }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option($0.value, $0.title) }
        }
        .padding(3)
        .background(Theme.muted, in: .capsule)
    }

    private func option(_ value: Value, _ title: String) -> some View {
        let selected = selection == value
        return Button {
            selection = value
        } label: {
            Text(title)
                .font(Theme.font(.subheadline, selected ? .bold : .regular))
                .foregroundStyle(selected ? onFill(value) : Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? fill(value) : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SpeechModelStatus: View {
    let model: SpeechModel

    var body: some View {
        switch model.state {
        case .checking:
            Text("確認中…")
        case .unsupported:
            Text("この端末は非対応")
        case .notInstalled:
            downloadButton("ダウンロード")
        case .downloading(let fraction):
            ProgressView(value: min(max(fraction, 0), 1)).frame(width: 100).tint(Theme.accent)
        case .installed:
            Text("用意できています")
        case .failed:
            downloadButton("もう一度")
        }
    }

    private func downloadButton(_ title: String) -> some View {
        Button(title) { Task { await model.download() } }.buttonStyle(AccentButtonStyle())
    }
}

// MARK: - APIキー

private struct APIKeyView: View {
    @Environment(AppState.self) private var state
    @State private var input = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("状態", value: state.hasAPIKey ? "保存済み" : "未設定")
                SecureField("新しいキーを貼り付け", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("キーを保存") { save() }
                    .disabled(trimmed.isEmpty)
                if state.hasAPIKey {
                    Button("キーを削除", role: .destructive) { delete() }
                }
                if let error {
                    Text(error).foregroundStyle(Theme.danger)
                }
            } footer: {
                Text("キーはこの iPhone のキーチェーンに保存し、キーボードと共有します。画面やログには出しません。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)
        }
        .tint(Theme.tint)
        .themedSubpage("APIキー")
    }

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let status = APIKeyStore.save(trimmed)
        if status == errSecSuccess {
            input = ""
            error = nil
        } else {
            error = "保存できませんでした（status=\(status)）"
        }
        state.refreshStatus()
    }

    private func delete() {
        let status = APIKeyStore.delete()
        error = status == errSecSuccess ? nil : "削除できませんでした（status=\(status)）"
        state.refreshStatus()
    }
}

// MARK: - 追加手順

private struct SetupGuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                step("マイク・音声認識を許可し、日本語の認識モデルを用意する（設定の「準備」）")
                step("iPhone の 設定 > 一般 > キーボード > キーボード > 新しいキーボードを追加 で kakitori を追加し、フルアクセスをオンにする")
                step("別のアプリ（メモなど）で kakitori キーボードに切り替え、「話す」ボタンで録音する（使い方は設定の「話し方」で選ぶ）")
                Text("このアプリを開いておく必要はありません（録音はキーボード内で行います）")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.subtext)
                    .padding(.horizontal, 6)

                SectionTitle("標準のキーボードが先に出るとき")
                step("見分け方: かなのキーボードの左上が「声」なら kakitori、「→」なら iOS 標準です")
                step("その場で替える: 左下の地球儀のキーを長押しして、kakitori を選ぶ")
                step("出にくくする: iPhone の 設定 > 一般 > キーボード > キーボード > 編集 で「日本語 - かな」を外す。英語のキーボードは予備に残す")
                Text("最初に出るキーボードは iOS とアプリが決めるので、kakitori からは選べません。外したキーボードは、同じ画面の「新しいキーボードを追加」で戻せます。パスワードや電話番号などの欄と、ほかのキーボードを使えないアプリでは、標準のキーボードが出ます")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.subtext)
                    .padding(.horizontal, 6)
            }
            .padding(18)
        }
        .themedSubpage("キーボードの追加手順")
    }

    private func step(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.ink).card()
    }
}

// MARK: - ライセンス

private struct LicenseView: View {
    private let text = Bundle.main.url(forResource: "Licenses", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            // 長いので、1 つの Text にまとめず段落ごとに遅延して描く
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(Theme.font(.footnote))
                        .foregroundStyle(Theme.ink)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .themedSubpage("ライセンス")
    }
}

// MARK: - ログ

private struct LogView: View {
    @State private var lines: [String] = []
    /// コピーした直後だけ、ボタンの表示を変える
    @State private var copiedAt: Date?
    private let refresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            ForEach(Array(lines.reversed().enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .listRowBackground(Theme.card)
            }
        }
        .overlay {
            if lines.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("ログはありません").font(Theme.font(.title3, .bold))
                    } icon: {
                        Image(systemName: "doc.plaintext")
                    }
                }
            }
        }
        .toolbar {
            Button(copiedAt == nil ? "コピー" : "コピー済み") {
                // 画面の表示より後に書かれた行も入れるため、読み直す
                lines = SharedLog.lines
                UIPasteboard.general.string = report(lines)
                copiedAt = Date()
            }
            .disabled(lines.isEmpty)
            Button("消去") {
                SharedLog.clear()
                lines = []
            }
        }
        .task(id: copiedAt) {
            // 続けて押すと待ちがやり直しになる
            guard copiedAt != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copiedAt = nil
        }
        .onAppear { lines = SharedLog.lines }
        .onReceive(refresh) { _ in lines = SharedLog.lines }
        .themedSubpage("ログ（新しい順）")
    }

    /// 不具合の調査でそのまま貼り付けられる文。ログは起きた順（古い順）に並べる
    private func report(_ lines: [String]) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let header = [
            "kakitori \(version) (\(build)) / iOS \(UIDevice.current.systemVersion)",
            "話し方: \(TalkMode.current == .hold ? "長押し" : "タップ") / 整形: \(PolishSetting.isEnabled ? "オン" : "オフ")（\(AIProvider.current.model.id)）",
            "ログ \(lines.count)行（古い順）",
        ]
        return (header + [""] + lines).joined(separator: "\n")
    }
}
