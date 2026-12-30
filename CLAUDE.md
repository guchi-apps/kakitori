# kakitori エージェント向けガイド

iOS の音声入力キーボード（キーボード拡張 + 本体アプリ）。声の入力のほかに、かな（フリック）・英字・数字の手入力もできる。中身は PoC を元にしたコードで、kakitori としての作り直しを Issue ごとに進めている。Issue は IssueDeck のサブPCのローカルセッションで実装する（無人実行の `claude-issue-dispatch.yml` は置いていない。前例は旧 `guchi-apps/aide-ios`）。

## ブランチ・PR

- `issue-<番号>` を `develop` から切り、`develop` 向けに PR を出す。ブランチ名から Issue を特定するので、この命名を崩さない（`.github/workflows/issue-labels.yml` が進捗を IssueDeck へ報告する）
- develop 向け PR が `develop` と競合したら `.github/workflows/claude-conflict-resolve.yml` が解消する（Linux で動くので Swift はビルドしない）
- 自動修復（#223。どれも Linux で動くので Swift はビルドしない）: CI の失敗は `claude-ci-fix.yml`、レビューの「要修正」は `claude-review-fix.yml`（レビューが人の判断は要らないと印を付けた指摘は自動で2回まで直し、ほかは人の確認で止まる。IssueDeck の「PRを自動修正」でも起動できる）、版上げ・リリースの PR は `claude-pr-repair.yml`
- develop 向け PR は `.github/workflows/claude-review-develop.yml` が判定する。方針は `merge-policy: relaxed`（ほかのリポジトリと同じ。#63）。リスクのあるパス（`.entitlements`・`ios/project.yml`・`Info.plist`・`version.json`・`.github/workflows/**` など）に触れた PR は必ず AI レビューにかかるが、それだけでは止まらない。AI レビューで要確認・要修正になった PR は人の確認（`00.check-user`＋`01.check-merge`）で止まり、それ以外は自動マージされる。本番（main）へは IssueDeck の公開画面で人が公開したときだけ入る
- `main` へ入ると `.github/workflows/ios-testflight.yml` が GitHub の macOS ランナーでビルドし、TestFlight の内部テストグループへ配布する（iPhone は TestFlight の自動アップデートで入れ替わる）。初期設定（App Store Connect へのアプリ登録・内部グループ）は #3。急ぐときや TestFlight を通さず試すときは、Mac mini で `ios/scripts/install-on-iphone.sh`
- Xcode は ITMS-90725（2027年4月以降は iOS 27 SDK＝Xcode 27 以降でないと TestFlight へ上げられない。#72）に備え、リポジトリ変数 `KAKITORI_XCODE_VERSION`（例 `27.0`）で切り替えられる。ランナーのイメージに Xcode 27 が入ったら設定し、Mac mini も `xcode-select` で上げる
- アプリアイコン（`ios/App/Assets.xcassets`）は山吹地に「声の波と入力カーソル」（#208）。TestFlight へ上げるのに要るので消さない

## リリース

新方式の公開フロー（`release/<番号>`、issue-deck#5712）で公開する。

1. IssueDeck の公開画面で「公開する」を押す → リリースブランチの作成・点検 → 版上げ（`.github/workflows/release-flow-version.yml` が `version.json` を書き換える）→ 本番反映（main へマージ）
2. TestFlight の配布（`ios-testflight.yml`）を待つか、Mac mini で `ios/scripts/install-on-iphone.sh` を実行する。origin/main の先頭（`KAKITORI_REF` で版を指定可）を一時 worktree に取り出し、xcodegen → 署名付きビルド（`MARKETING_VERSION` は `version.json` から）→ iPhone にインストール・起動。git の状態は変えない。過去の版は `v<版>` のタグで指定する（v0.5.0 以前はタグが無いので SHA。`git log origin/main --first-parent --format='%h %cs %s' -- version.json`）
3. TestFlight の配布に成功すると `ios-testflight.yml` が `v<版>` のタグと GitHub Release を作る。実機の確認は、IssueDeck のリリース履歴で版ごとに記録する（#92）。公開を稼働確認の質問で止めない扱いは IssueDeck 側の設定で、反映されるまでは画面の質問に答える
- 版の起点は `main` の `version.json`。無いと版上げは失敗する（`release-flow-version.yml` の `bump-command` が止める）
- 版番号の正はルートの `version.json`。`ios/project.yml` の `MARKETING_VERSION` は Xcode で直接開いたときの既定値で、リリースでは上書きされる
- エージェントはリリースしない（実機の確認が要るため）

## 検証コマンド

| 目的 | コマンド | どこで |
|---|---|---|
| 軽い点検（CI と同じ） | `python3 ios/scripts/check-project.py` | どこでも |
| ビルドが通るか | `ios/scripts/remote-build-check.sh` | サブPC（Tailscale 越しに Mac mini でビルド）か Mac |
| Windows 版のテストとビルド | `dotnet test windows/Kakitori.Tests`・`dotnet publish windows/Kakitori -c Release -r win-x64 --self-contained`・`windows/installer/build.ps1` と `test.ps1` | CI の `windows`・`windows-installer` ジョブ（インストーラーは Windows だけ。.NET 10 SDK があれば Linux でもコンパイルとテストはできる） |

- `check-project.py` は `project.yml` の sources の実在・出典表記・API キーの混入だけを見る。**ビルドの代わりにはならない**
- `remote-build-check.sh` の Mac 上の作業ディレクトリは既定が全 worktree 共通なので、並行するセッションがあると別の作業ツリーがビルドされうる。`MAC_WORK_DIR=/tmp/kakitori-ios-build-check-<Issue番号>` を付けて実行する
- Swift を変えたら、PR を出す前に `remote-build-check.sh` を通す。Mac mini に届かず実行できなかったときは、PR に「ビルドしていない」と書く

## 構成

- `ios/project.yml` — XcodeGen の設定。`.xcodeproj` はここから生成し、コミットしない（`.gitignore` 済み）。ファイルを足したり消したりしたら `xcodegen` で作り直す
- `ios/Keyboard/` — キーボード拡張（UIKit）
  - `KeyboardViewController.swift` — 「🎙 話す」（Web 方式）のボタン、結果の整形と入力、面の切り替えと手入力の反映
  - `KeyboardView.swift`（声の面）・`FlickPadView.swift`（かな・数字のフリック）・`AlphabetKeyboardView.swift`（英字と、同じ配列の数字・記号）
  - `KeyFeedback.swift` — 手入力の面のキーのクリック音・振動・押している色。音は入力ビューが `KeyboardInputView` であることが条件
  - `KeyHitArea.swift` — 手入力の面のキーのすき間と端の余白に触れたとき、いちばん近いキーへ渡す（#352。距離の上限あり）。透明な場所へのタッチは iOS が渡さないことがあるとされるので、面の背景にごく薄い色を敷く。外さない。実機では未確認
  - `DeleteKey.swift` — 全部の面の削除キー。左へ滑らせて離すと改行の手前まで消す（カーソルの前の文はアプリが返した範囲まで。#137）。左へ滑らせてから上へ動かして離すと、カーソルの前をすべて消す（返った分を消しては読み直す。別の操作や音声の文の入力で止める。実機では未確認。#193）
  - `KanaComposer.swift` — 入力中の読みとかな漢字変換。[AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)（`ios/Packages/ZenzKanaKanji` で `ZenzaiCPU` の trait を付けて取り込み、版もそこで固定）を使い、端末内だけで変換する。学習はしない。絵文字辞書は配布元にライセンス表示が無いので使わず（`textReplacer: .empty`）、ビルドの後に拡張から取り除く（`project.yml` の `postBuildScripts`）。依存の版（間接の依存も）は `ios/Package.resolved` で固定する。ライセンス表示は `ios/App/Licenses.txt`
  - `DictationSession.swift` — 録音と文字起こしをプロセスで1つ持つ。画面は出るたびに引き継ぐ（#112）
  - `WebAudioCapture.swift` — 見えない `WKWebView` で `getUserMedia` を使って録音し、16 kHz の PCM を返す。stephancill/ios-keyboard-dictation（MIT License）からの取り込み。**出典の記載を消さない**
  - `DictationDraft.swift` — 聞き取ってまだ入力していない文。画面が作り直されても続けられるように拡張の中に保存し、入力か破棄で消す（放置は24時間で消す）
  - `LivePolisher.swift` — 録音中に、話の切れ目（0.8秒）か60文字たまるごとに全文を整え、帯に出す（整えた文は通常の色、まだの続きは灰色。#195）。入力欄には止めるまで入れない。止めたときの文が整え済みならそれを入力し、違えば全文を整え直す。画面外では送らない。設定の「話しながら直す」でオフにできる。間隔の値は仮で、体感・利用料・メモリは実機で未確認
  - `LastInput.swift` — 直前の音声入力。カーソルが当たっておらず文が入らなかったときに、帯の「コピー」で取り出せる（#168）。拡張の中に10分だけ保存し、次の音声入力で置き換える。試し書きの文は保存しない
- `ios/App/` — 本体アプリ（SwiftUI）。ホーム・履歴・AI・設定の4タブ（`ContentView.swift`）。録音は試験中の方式（#160）だけ
  - `Theme.swift` — 色（無地の白・黒に山吹）・書体・見出し・カード。見た目はここに寄せる（#208）。文字は同梱の LINE Seed JP（`App/Fonts/`。`project.yml` の `UIAppFonts` に登録）で、`Theme.font(_:_:)` で指定する。標準の `.font(.footnote)` などは iOS の書体になるので使わない。List・Form の見出しと補足も明示する。キーボードはメモリを増やさないため iOS 標準の書体のまま
  - `TestTypingView.swift` — 原稿用紙のタップで開く試し書き。開いている間は `TestTyping`（`ios/Shared/Shared.swift`）の印を書き続け、キーボードはその間に話した・打ち始めた内容を履歴・集計・打った語に残さない（#101。判定は記録時ではなく話し始め・打ち始め）
  - `AppState.swift` — 4画面が共有する状態。履歴と集計はキーボードが書くので、前面に戻るたびに読み直す
- `ios/Shared/` — 両方で使う App Group・共有ログ・音声認識の共通設定・API キーの Keychain
  - `Transcriber.swift` — 録音 1 回分の文字起こし（SpeechAnalyzer + SpeechTranscriber）
  - `AppRecording.swift` — 本体アプリで録音する方式（#160・試験中）の受け渡し。本体アプリ（`AppRecorder.swift`・`PiPController.swift`）が待機している間だけ、キーボードは録音を本体アプリに頼み、移動中も録音が続く。小窓は「通話」（ビデオ通話の PiP。小窓が見えない）が標準で、「動画」も選べる。どちらも実機で録音できた。開始の依頼は1回だけ有効（3秒で失効）で、停止は録音の番号を指定する。小窓を出せないときは待機をやめる。音声の経路が変わったらエンジンを作り直す（実機では未確認）。一度待機を始めると、アプリを開くたびに自動で待機する（実機では未確認）。長時間の待機は未確認。Bluetooth は音楽用の接続（A2DP）だけを許可し、Bluetooth のマイクは使わない（通話用の HFP を許すと、待機だけで車が通話モードになる、という推定。#221）。待機中は再生用（`.playback`）で、録音中だけ録音用（`.playAndRecord`＋`.duckOthers`）に切り替え、終わったらセッションを一度止めて戻す（録音用のままだと待機だけで音楽が通話のような音になる、という推定。#263）。背面で切り替えてマイクを開けるか・開き直せるか、車・Bluetooth での動きは実機で未確認。マイクを開けなければ待機を終え、次はキーボードで録音する。設定の「待機中も録音用の設定にする」で前の動きに戻せる。録音中にほかのアプリの小窓（YouTube など）に替わって自分の小窓が閉じても、開いているマイクで録音を続け、文を渡し終えてから待機を終える（#264。その間はセッションを開き直さない。音声が届かなくなれば約10秒で終える。閉じた後もマイクが使えるか、小窓の交代が原因かは実機で未確認）。小窓が無いと新しくマイクを開けず、背面から出し直すこともできないので、以後は本体アプリを開くまでキーボードだけの録音になる。「待機していてほしい」印（`isWanted`）があるのに止まっているときは、キーボードの帯で案内する
  - `TextPolisher.swift` — 認識結果を選んだ提供元（Claude API か ChatGPT のプランの枠。#245）で整える（単語の固有名詞の判定も同じ通信を使うので、本体アプリにも入る。#212）。モード（`PolishMode`。会話・メモ・Issue。帯の左下のボタンのタップで順に替えるか長押しの一覧から選び、拡張の中に覚える）ごとのプロンプトは `eval/prompts/` の `rules.txt`・`memo.txt`・`issue.txt` と同じ文面（`check-project.py` が点検する）。変えるときは先に `eval/` で確かめる。入力した後にモードを替えると、認識結果から整え直して置き換えられる（#164）
    - 選んだ文に声で指示する（#198・#232）: 入力欄で文を選ぶと「声で指示」が出る。話した内容（`eval/prompts/edit.txt`）が直す指示なら直した文を帯に出し、「置き換える」を押したときだけ選んだところを置き換える。質問なら答えを帯に出し、文は変えない（文字数はアプリが数えて渡す）。「話して上書き」は確認せず置き換える。整形が使えない・パスワードの欄・まだ入力していない文があるときは出さない。指示が分からない・失敗した・待つ間に選択が変わったときは文を変えない。指示の録音は `DictationSession` の `isInstruction` で本文と分け、`DictationDraft` に残さず、画面が外れたら取りやめ、`LivePolisher` にも渡さない。直した文と答えは履歴に残さない（置き換えた文は「コピー」用の `LastInput` に入る）
    - iOS の選択メニューへの項目の追加と、別のキーボードからの切り替えは、キーボードからはできない。選択の変化がどのアプリでも届くかは実機で未確認。長い選択の `selectedText` は最初の一文と最後の一文だけになる（#228 の実測）。2つは半角空白2つでつながって届くので、空白が2つ並ぶ箇所も区切りとみなす（#328。直した版の実機の確認はまだ）。そのまま置き換えると途中が消えるので、末尾のほかに文の区切りがある選択は、コピーされた全文を使う（`ios/Keyboard/SelectionText.swift`。#287）
    - 全文として使うのは、キーボードがその選択を最初に見た後に更新され（`changeCount`）、先頭と末尾が届いた文と一致するクリップボードだけ。一致しなければ案内して置き換えない。「元に戻す」もコピーした全文を戻す。6,000文字の上限は全文にかける。拡張からの `UIPasteboard` の読み取り・貼り付けの許可の確認（長押し中を含む）・届く区切りの文字（共有ログの `[edit]` に番号を残す）・区切りの無い英文や箇条書きが省かれないかは実機で未確認
  - `AIProvider.swift` — 整形・声で指示・固有名詞の判定に使う提供元（#245）。標準は Claude API、本体アプリの「AI」で ChatGPT のプランの枠（`gpt-6-luna`）に替えられる。準備ができていないときに、もう一方へ黙って切り替えない（文の送り先が変わるため）
  - `ChatGPTAccount.swift` — 「Sign in with ChatGPT」のトークン（Keychain だけに置く）と更新。更新するとリフレッシュトークンも入れ替わるので、Keychain の札（`RefreshLease`）で本体アプリとキーボードの中の1つだけが更新し、呼び出し元の取り消しでは止めない。API が 401 を返したら更新して1回だけやり直し、それでも 401 ならトークンを残したまま未ログイン扱いにする（ログアウトで取り消せる。ログインが切れた後も、ログアウトのボタンは出す。#277）。ログイン画面は `ios/App/ChatGPTLogin.swift`: 戻り先は `http://127.0.0.1` だけなので、アプリの中で待ち受けて `kakitori://` へ転送する。iOS での使い方は公式の資料に無いが、実機でログイン（途中で別のアプリへ移るのを含む）・整形・1時間以上後の利用・ログアウトが動いた（0.16.0。#273。401 の後の扱いは未確認）。応答が遅いので打ち切り時間は Claude より長い（`TextPolisher.swift` の `TimeLimit`。計測は `eval/README.md`）
  - `WordDictionary.swift` — 単語帳（App Group の UserDefaults、合計100語まで）。履歴に3回以上出るカタカナ語・英字の語のうち固有名詞は自動で登録し（50語まで。音声入力のたびにキーボードが、前面に戻るたびに本体アプリが履歴から求め直す）、間違いは人が消す（消した語は自動では戻さない。#186）。固有名詞かは、ホームの単語送信の案内で「わかった」を押した後、本体アプリが整形オンのときに未判定の語だけを API へ送って判定し（`eval/prompts/proper.txt`）、結果を覚える。漢字の固有名詞は対象外（送る語が大きく増えるため。#212）。端末の `NLTagger` は日本語の固有表現を判定できない（macOS で確認）。手で打った語は、登録すると整形で外部へ送ることになるので自動では登録せず候補に出す。キーボードが確定した認識結果の置き換え（自分で登録した語だけ）と整形の指示（全部）に使う。`SpeechTranscriber` は単語の一覧（`contextualStrings`）を無視するとされるため、認識には渡さない（#86。実機では未確認）。別枠の「キーボードの登録」（読み→文字、100件まで。中黒やメールアドレスなど。#215）はかな面の候補と呼び出しの一覧（#261）に出すだけで、音声の置き換えにも整形にも使わず外部へ送らない。単語にも任意で読みを付けられ、同じく候補に出る。読みは完全一致だけで、候補から入れた登録の文字は打った語に数えない（実機では未確認）
  - `AIUsage.swift` — 整形に使うモデルの名前・単価と、日ごと・モデルごとのトークン数（App Group の UserDefaults、60日分。文の内容は持たない）。キーボードと本体アプリが API の応答の `usage` を足し（書き手ごとに別のキーにして読むときに合算する。同じキーだと加算が消える）、本体アプリの「AI」が単価を掛けて利用料の目安（ドル。今月の合計・入出力の内訳・日ごと）にする。Claude（山吹）と ChatGPT（青緑）はグラフと表で分けて出し、画面上部の今月の金額だけは合算する。ChatGPT はプランの枠で請求が出ないので、同じ量を API の従量課金で使った場合の換算（#327。キャッシュの割引は数えない）。モデルを替えるときは単価も公式の価格で直し、前のモデルを `AIModel.all` に残す。試し書きの整形も費用がかかるので数える（#165）
  - `AIUsageSender.swift` — `AIUsage` の日ごと・モデルごとの累計を AIDE へ送り、ステータスハブの「アプリ別のAI利用」に出す（#210。受け口の仕様は guchi-apps/aide の `docs/kakitori-ai-usage.md`）。送るのは日付（西暦に直す）・モデル名・回数・トークン数だけで、項目を足すと AIDE が全体を断る。本体アプリの「AI」で送信用トークンを保存するまで送らない。使用量を記録した後（キーボード・本体アプリ）と本体アプリを開いたときに送り、内容が同じなら送らない。401 の後は、貼り直すか「今すぐ送る」まで自動では送らない。端末は1台が前提。実機では未確認
  - `InputHistory.swift` — 入力した文の履歴（App Group の `History/` に 1 件 1 ファイル、新しい500件まで、ファイル保護・バックアップ対象外）と日ごとの集計（本文を持たないので履歴を消しても残る）。キーボードが `insert()` で書く。入力せずに終わった文（中断・時間切れ・入力先の変化など）も、録音の終わりと画面を出したときに「未入力」（`isHeld`）として残し、入力したら同じ記録を置き換える（入力の前に履歴をオフにしていたら記録を消す。#231。集計・原稿用紙・単語帳には、入力した文だけを使う。破棄で消すが、コピーした文は残す）
- `ios/POC-RESULTS.md` — PoC の検証結果。どの方式が実機で動き、どれが動かなかったか（理由とエラーコード付き）

## Windows 版（`windows/`。#279）

タスクトレイに常駐し、Ctrl+Alt+Space で録音を開始・停止して、整えた文を使っているアプリへ貼り付ける。iOS 版とコードは共有しない（共有するのは `eval/prompts/` の整形と声の指示のプロンプトだけ。埋め込みリソースとして取り込む）。かな入力は作らない。録音・認識・貼り付けは実機で動いた（#303）。**GPU での認識は実機で未確認。**

- `Kakitori.Core/` — 画面に依存しない部分（整形の通信、無音の判定、認識モデルの取得）。整形と声の指示のリクエストの形・打ち切り時間・応答の読み方・失敗時の扱いは iOS 版の `TextPolisher.swift` に合わせる（モデルの名前も両方にある）
  - ChatGPT のプランの枠（#284）: `ChatGPTAccount.cs`（トークンの更新・取り消し）と `ChatGPTLogin.cs`（ブラウザで許可を取り、`127.0.0.1:53682` で受ける）。確かめる内容と 401 の扱いは iOS 版と同じ。トークンは DPAPI で暗号化して `%LOCALAPPDATA%\kakitori\chatgpt.bin` に置く（更新のたびに入れ替わるので、ほかの PC へ同期させない）。選んだ提供元の準備ができていなくても、もう一方へ切り替えない。ログインは実機で未確認
- `Kakitori/` — 常駐アプリ（.NET 10 の WinForms。録音は NAudio、認識は Whisper.net）
  - `MainForm.cs` — 起動すると開くウィンドウ（準備の状況・録音ボタン・できた文とコピー。#301）。閉じても隠すだけ。2つ目の起動は名前付きイベント `kakitori-show` で開かせる。止めたときに自分の画面が前面なら貼り付けず、ほかの画面（単語帳・履歴など）が前面ならメインウィンドウを前に出す（#317）。実機では未確認
  - ショートカットキー（`Hotkey.cs`・`SettingsForm.cs`。表記と保存の形は `Kakitori.Core/HotkeyChoice.cs`）は起動し直さずに登録し直せる。設定の欄を選んでいる間は登録を外す。Ctrl+A・C・V・X・Z は選べない。手順の説明は欄の上に置いて消さず、結果・入力待ち・使えない理由（`HotkeyChoice.Problem`）はその下の行に出す（#336。実機では未確認）
  - 右Alt を含むキー（#325）: `RegisterHotKey` は左右を区別できないので、別スレッドの低レベルキーボードフックで受けて相手のアプリへ渡さず、未割り当てのキーを挟んでメニューへの移動を止める。ほかのアプリとの重複は分からない。管理者権限の画面が前面のときは反応せず、右Alt が AltGr になる配列は対象外。実機では未確認
  - `Recognizer.cs` — 起動時にモデルを読み込み、Vulkan 版（GPU）で動かす。使えなければ CPU（#303）。GPU が無くても Whisper は黙って CPU で動くので、Whisper のログ（`using Vulkan…`）で見分ける。Whisper.net の版を上げるときは、この文言が変わっていないか確かめる。ドライバーの中で落ちると例外で受け取れないので、使っている間だけ印を置き（`Kakitori.Core/GpuGuard.cs`）、残っていたら次の起動から CPU にする。GPU のメモリ不足・古いドライバーでの動きと、常駐中のメモリの量は実機で未確認
  - 録音中の表示（#310）: `Kakitori.Core/LivePreview.cs` が無音で区切って確定させ、未確定の部分だけを認識し直す（本番の認識と同時には動かさない。打ち切りは GPU の失敗と扱わない）。小窓（`StatusWindow.cs`）は画素ごとの透明度を持つウィンドウに自分で描き、透けは出した瞬間の後ろの画面をぼかしたもの。見た目はモノクロで控えめにする（利用者の指定）。実機の見た目・遅れ・CPU だけの PC での重さは未確認
  - 選んだ文への声の指示（#284）: 指示のキー（標準は右Alt+Space）で選んだ文を読んで録音し、結果を `EditForm.cs` に出す。「置き換える」を押したときだけ、選択を読み直して同じなら置き換える（`Paster.cs`）。選んだ文は Ctrl+Insert で読む（Ctrl+C はターミナルの処理を止めるので使わない。コピーするのは相手のアプリなので除外の指定を付けられず、Windows のクリップボード履歴と同期には残りうる）。指示のキーは設定で選べ、録音のキーと重なる組み合わせは保存できない（起動時に重なるときは `HotkeyChoice.ForEdit` が Ctrl+Alt+Shift+Space にする）。キーを選ぶ間は両方の登録を外す。選ばずに行をコピーするエディタは、クリップボードの目印（`Kakitori.Core/LineCopy.cs`）で選択なしと扱う。選んだ文・指示・答えは履歴にもログにも残さない。どのアプリで読めるか・置き換えられるかは実機で未確認
  - 工程ごとの時間は `%LOCALAPPDATA%\kakitori\timings.txt`（`TimingLog.cs`）。文は書かない
- `Kakitori.Tests/` — Core のテスト
- 文字起こしは PC 内の Whisper（large-v3-turbo の量子化版。版と SHA-256 を固定して初回に取得）。音声は外へ送らない
- API キーは DPAPI で暗号化して `%APPDATA%\kakitori` に置く。認識結果と整形結果は、履歴のほかにはファイルにもログにも残さない
- 履歴（`Kakitori.Core/History.cs`。1件1ファイル、500件まで、初期値オン）と単語帳（`WordDictionary.cs`。100語まで）も DPAPI で暗号化する（#283）。履歴は外部へ送らない。単語帳のファイルがあるのに読めないときは、空として扱わず保存を止める（上書きで消えるため。#317）。単語は整形と声の指示のたびに API へ送る。置き換えの決まりと整形の指示の文面は iOS 版（`WordDictionary.apply`・`TextPolisher.dictionarySection`）に合わせ、変えるときは両方直す。固有名詞の自動登録と日ごとの集計は無い。画面（`HistoryForm.cs`・`DictionaryForm.cs`）は実機で未確認
- CI のジョブは `ci.yml` に置く（自動マージ前の CI 待ちと自動修復は「CI」だけを見る）
- `installer/` — インストーラー（Inno Setup。GitHub のランナーに入っているものを使う。#302）。`build.ps1` が発行と作成、`test.ps1` が CI での導入・起動中の上書き・アンインストールの確認。管理者権限なしで `%LOCALAPPDATA%\Programs\kakitori` へ入れる。`AppId` は変えない（更新にならず、別のアプリとして入る）。起動中のアプリは、名前付きイベント `kakitori-quit` で終了を頼み、ミューテックス `kakitori-single-instance` が消えるのを待つ（名前は `Program.cs` と揃える）。自動起動は `HKCU` の `Run`（`Startup.cs` と同じ値）で、更新では変えない。署名はしない
- 自動更新（#324）: `Kakitori.Core/AppUpdate.cs`（GitHub Releases の確認・取得と SHA-256 の照合、結果の記録）と `Installation.cs`、`TrayApp.cs`。インストーラーで入れたものだけが対象で、PC に10分触っていないときに `/VERYSILENT /RELAUNCH=1` で入れ替える。起動し直すのは `kakitori.iss` の `DeinitializeSetup`（失敗して前の版が残ったときも起動するため、`[Run]` にしない）。失敗した版は自動で繰り返さない。メインウィンドウの下端にも版と更新ボタンを出し（#344。インストーラーで入れたものだけボタンを出す）、トレイのメニューと同じ処理を呼ぶ。ウィンドウから更新したときだけ、起動し直した後にウィンドウを開く（`/RELAUNCH=2`）。Release のファイル名 `kakitori-setup.exe`・タグ `v<版>`・`AppId` を変えると、入れてある版が更新できなくなる。実機では未確認
- 配布: 版は `version.json`（iOS と共通）。公開すると `ios-testflight.yml` が `v<版>` の Release に `kakitori-setup.exe` を付ける（Release は TestFlight の配布が成功したときにできるので、失敗すると Windows 版も付かない）。develop の版は CI の成果物 `kakitori-windows`（30日で消える）
- まだ無いもの: 単語の自動登録、話しながら直す

## 音声認識は端末内だけ

- 文字起こしは `SpeechAnalyzer` + `SpeechTranscriber`。`SFSpeechRecognizer` の認識タスクや `DictationTranscriber` は、音声が端末の外へ出る経路になりうるので使わない（`check-project.py` が落とす）。使えないときは理由を出して止め、別の認識方式へ切り替えない
- 認識モデルのダウンロードは本体アプリだけで行う。キーボード拡張は `assetInstallationRequest` を呼ばない
- 最低 OS は iOS 26.0
- キーボード拡張で SpeechAnalyzer が動くこと・メモリ上限内で 1 分程度録音できることは実機で未確認（#8）

## 手入力

- 打った文は履歴に残さず、どこにも送らない（例外は、選んで「声で指示」を使ったときだけ。#198）。単語帳の候補のために、確定した変換と英字の語・回数だけを持つ（`ios/Shared/TypedWords.swift`。読みは持たない。「入力した文を残す」がオフなら数えず消す。パスワード・メール・URL の欄は数えない。#87）
- 前の文に合わせるニューラル変換 zenz（#248・試験中。本体アプリの設定で、オフ（初期値）・xsmall・small）: 打ち始めに取ったカーソルの前の文（40文字まで。パスワードの欄では取らない）に確定した文字を足して渡す。CPU だけで動かす。空きが少ない・メモリの警告・読み込みの途中で止まった形跡があるときは辞書だけに戻し、理由とメモリを共有ログ（`[zenz]`）に残す。途中で止まって使わない重みは、設定画面にも出す。空きのしきい値は仮で、拡張のメモリに収まるかは実機で未確認。測って重みを1つに決めるまで両方（約95MB）を同梱する
- 重みは Git に入れず、ビルドのたびに `ios/scripts/fetch-zenz.sh` が版と SHA-256 を固定して Hugging Face から取る（`~/Library/Caches/kakitori-zenz` に残る）。依存の llama.cpp は動的フレームワークで、拡張の依存だけでは埋め込まれないので、本体ターゲットで `Frameworks/` へ入れる（`project.yml`。外すとキーボードが起動しない）
- 入力中は、候補の帯の上に打ったままの読みを1行で出す（下線の文字は変換後の表記になるため。長いときは先頭を省く。#267。実機では未確認）
- 変換の辞書はキーボード拡張のメモリを使うので、かなを最初に打つまで読み込まない。録音と同居してメモリ上限に収まるかは実機で未確認
- 登録の呼び出し（#261）: かな面の「小゛゜」のキーは、打っていないときは登録の一覧を開く（「キーボードの登録」と自分で登録した単語。自動の登録は出さない）。選んだ文字は打った語に数えない。実機では未確認
- 英字の面の予測（`EnglishPredictor.swift`。#357）: 打ちかけの英単語の続きと打ち間違いの直しを、キーの上の帯に出す。iOS の `UITextChecker`（端末内）を使い、単語帳の英字の語とよく打った英字の語を先に出す。押すと置き換えて空白を足し、空白を打っただけでは直さない。次の単語の予測はしない。文を選んでいる間・語の途中・パスワードとメールと URL の欄では出さない。実機の速さとメモリは未確認
- ライブ変換（本体アプリの設定。初期値オン。#204）: 下線部分に読みではなく読み全体に対応する先頭候補を出し、先頭の文節が数打鍵続けて同じで後ろに読みが十分残るときは自動で確定する（`KanaComposer.swift`。長さと回数は仮で、実機の体感は未確認）。かなのまま入れるときは、2番目の候補に出る読みを選ぶ。前の文を見るのは上の zenz がオンのときだけ
- 変換ライブラリの打ち間違い補正は `needTypoCorrection: false` で切る（#358）。指定を外すと iOS だけオンになり、「ちかい」が「違い」になる。Mac の評価では既定がオフなので気付けない（`check-project.py` が落とす）
- 打ち間違い（`KanaTypo.swift`。#249）: 手が止まったら、読みを 1 か所変えたもの（フリックの向き・濁点と小書き・重複・入れ替わり・抜け）を辞書で変換し、点数が読みどおりより大きく高ければ直した文を候補に足す。下線の文字は置き換えない。探索は zenz がオンでも辞書だけで行う。しきい値は `eval/kana/README.md`。実機の時間とメモリは未確認。打った文は変換のために外へ送らない。前の文に合わせる手段として jev・Claude・Apple の端末内モデルと比べた記録も `eval/kana/README.md`（#219）

## 検証で分かっている前提（変えるときは実機で確かめ直す）

- バックグラウンドの本体アプリは、無音再生で生かしていても新しくマイクを開けない（`'what'` で拒否）。PiP の小窓が出ていれば開ける
- キーボード拡張内の `WKWebView` + `getUserMedia` なら、本体アプリも PiP も無しで録音できる。`WKWebView` は表示中のビューに置いたままにする（1×1 pt・透明度 0.01）。HTML は `https://` のベース URL で読み込む
- キーボードが画面から外れても録音を続ける（#112。#102 の「離れたらマイクを閉じる」は、移っている間の声が抜けるため廃止）。画面外は最長60秒で、超えたら文を保持する。次に出た画面が録音を引き継ぎ、停止ボタンを押した画面のカーソル位置へ入れる。ボタンを押さずに終わった録音（中断・時間切れ）は入力せず保持し、5分以内に開き直すと自動で聞き取りを再開する（拡張が止められていて戻るのが遅れても、5分は画面外の上限を過ぎない時刻から数える。#124）。`WKWebView` を別の画面へ移しても切れないかは実機で未確認
- 画面が外れると iOS がマイクをミュートし、戻るまで解けない（0.10.1 の実機で確認。#153）。WebKit のソースでは、`UIBackgroundModes` に `audio` が無いアプリ・拡張だけページが隠れるとミュートする（本体アプリに入れても効かない）。ただしキーボードの `Info.plist` にこのキーがあると App Store Connect がアップロードを拒否する（ITMS-90363。0.10.2 の配布で確認）ので、入れない。画面外のミュートは未解決（別の方法は #160 で調べる）
- 移った先のキーボードは別のプロセスで立ち上がることがある（#153）。保持した文の続きから新しい録音を始めるので、元のプロセスは `DictationDraft` の番号が替わったのを見て自分の録音を捨てる。切り替わりの間（新しいマイクが開くまで）の声は抜ける
- 録音中の表示のまま声が入らなくなることがある（#140。iOS がマイクをミュートしたまま戻さない、という推定で、実機では未確認）。`DictationSession` が画面の出ている間だけ1秒ごとに音声を見て、途絶（3秒）・ミュート（2秒）・完全なゼロの連続（6秒）なら、文字起こしを続けたままマイクを開き直す。続けて2回で戻らなければ文を保持して終える。どれで止まったかは共有ログの「マイクを開き直す（理由）」で分かる
- 録音中にアプリを切り替えると、iOS がキーボードの画面（`KeyboardViewController`）を破棄して作り直すことがある（プロセスは残る。実機のログで確認）。同時に動かせる音声認識の数には上限があり、超えると `SFSpeechErrorDomain Code=16`（`insufficientResources`）で失敗する。録音と `Transcriber` は画面に持たせず `DictationSession`（プロセスで1つ）が持つ。画面ごとに作ると、認識が裏に残って以後の録音がすべて失敗する（#103）
- キーボードの下の帯の地球儀とマイクは iOS が出す（Face ID 搭載機）。マイクは `hasDictationKey = true` で消せるとされる（Apple の資料。実機では未確認。#114。`viewDidLoad` では効かないという他のアプリの報告があり、`viewDidAppear` で設定する）が、押したときの動きは変えられず、帯の中に自前のキーも置けない。地球儀は消せない
- 入力欄を開いたときに最初に出るキーボードは iOS とアプリが決め、拡張から自分を選ばせる方法は見つかっていない（#236）。標準の「日本語 - かな」が先に出るときは、iPhone の設定で外してもらう（出にくくなるとされる。実機では未確認。手順は本体アプリの「キーボードの追加手順」）。写真での見分け方: かなの面の左上が「声」なら kakitori、「→」なら iOS 標準
- 元のアプリへ自動で戻る非公開 API（`_systemNavigationAction`）は実機で失敗した
- キーボードのフルアクセスが必要。マイク・音声認識の許可は本体アプリで取り、キーボードの Info.plist にも利用目的の説明文が要る

## ビルドと実機

- Linux（サブPC）では `xcodebuild` も署名も実機確認もできない。**ビルドの成功や実機での動作を装わない。** PR には「ビルドしていない」「実機で確認していない」と事実のまま書く
- Mac mini でのビルドは、出力先（`-derivedDataPath`）を iCloud Drive の外に置く。中に置くと codesign が `resource fork, Finder information, or similar detritus not allowed` で失敗する
- SSH 越しでも、先に `security unlock-keychain ~/Library/Keychains/login.keychain-db` でキーチェーンを開ければ、`xcodebuild -allowProvisioningUpdates` が Xcode のアカウントで署名プロファイル（App ID・App Group の登録を含む）を作れる（12/20 に確認）。開けていないと `No Accounts` になる。Bundle ID や Capability を変えたときもこれで作り直せる
- Team ID と Bundle ID の接頭辞は `ios/project.yml` の `DEVELOPMENT_TEAM` / `BUNDLE_PREFIX`

## 秘密情報

- Claude API のキー、ChatGPT のトークン、使用量の送信用トークン（`AIUsageSender.swift`）をリポジトリ、PR、Issue、ログに残さない。本体アプリで入力して Keychain に保存し、キーボードと共有する（アクセスグループは App Group の ID。`APIKeyStore.swift`）
- 話した内容（認識結果）は個人的な内容を含む。本番の機能では、共有ログに認識結果を平文で残さない（PoC のログは検証用）。履歴は端末内にだけ置き、文そのものを履歴から外部へ送らない。ただし整形がオンのときは、履歴に何度も出るカタカナ語・英字の語を固有名詞の判定のために選んだ提供元（Anthropic か OpenAI）の API へ送り（#212）、固有名詞は単語帳へ自動で登録して（`WordDictionary`。#186）整形でも送る。履歴から作るものを足して外部へ送るときは、画面の案内と説明もあわせて直す

## 手作業の頼み方

ユーザーにお願いする手作業は、ターミナルにコピペで実行できるコマンドの形で出す。長いコマンドは貼り付け時に改行が入りやすいので短く分ける。画面でしかできない操作（Xcode の Signing & Capabilities、iPhone の設定など）は、その旨を書いて画面の手順で書く。
