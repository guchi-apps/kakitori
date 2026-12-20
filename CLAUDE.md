# kakitori エージェント向けガイド

iOS の音声入力キーボード（キーボード拡張 + 本体アプリ）。今は PoC のコードを `ios/` に取り込んだだけの状態で、guchi-apps の他リポジトリと同じ運用（develop ブランチ、共有ワークフロー、CI、リリース、TestFlight 配布）はまだ整っていない。整えるのは最初の Issue の仕事。

## 構成

- `ios/project.yml` — XcodeGen の設定。`.xcodeproj` はここから生成し、コミットしない（`.gitignore` 済み）。ファイルを足したり消したりしたら `xcodegen` で作り直す
- `ios/Keyboard/` — キーボード拡張（UIKit）
  - `KeyboardViewController.swift` — 「🎙 話す」（Web 方式・本命）と「アプリ経由」（予備）のボタン、結果の入力
  - `WebAudioCapture.swift` — 見えない `WKWebView` で `getUserMedia` を使って録音し、16 kHz の PCM を返す。stephancill/ios-keyboard-dictation（MIT License）からの取り込み。**出典の記載を消さない**
- `ios/App/` — 本体アプリ（SwiftUI）。権限のリクエスト、ログ表示、予備の録音方式（PiP で待機・マイク常時オン）
- `ios/Shared/` — 両方で使う定数、App Group の共有ログ、Darwin Notification
- `ios/POC-RESULTS.md` — PoC の検証結果。どの方式が実機で動き、どれが動かなかったか（理由とエラーコード付き）

## 検証で分かっている前提（変えるときは実機で確かめ直す）

- バックグラウンドの本体アプリは、無音再生で生かしていても新しくマイクを開けない（`'what'` で拒否）。PiP の小窓が出ていれば開ける
- キーボード拡張内の `WKWebView` + `getUserMedia` なら、本体アプリも PiP も無しで録音できる。`WKWebView` は表示中のビューに置いたままにする（1×1 pt・透明度 0.01）。HTML は `https://` のベース URL で読み込む
- 元のアプリへ自動で戻る非公開 API（`_systemNavigationAction`）は実機で失敗した
- キーボードのフルアクセスが必要。マイク・音声認識の許可は本体アプリで取り、キーボードの Info.plist にも利用目的の説明文が要る

## ビルドと実機

- Linux（サブPC）では `xcodebuild` も署名も実機確認もできない。**ビルドの成功や実機での動作を装わない。** PR には「ビルドしていない」「実機で確認していない」と事実のまま書く
- Mac mini でのビルドは、出力先（`-derivedDataPath`）を iCloud Drive の外に置く。中に置くと codesign が `resource fork, Finder information, or similar detritus not allowed` で失敗する
- SSH 越しの `xcodebuild` からは Xcode でサインインしたアカウントが見えない（`-allowProvisioningUpdates` でも `No Accounts`）。署名プロファイルは Mac mini の画面の Xcode で一度ビルドして作る。Capability（App Group など）を変えたら作り直す。SSH では先に `security unlock-keychain` が要る
- Team ID と Bundle ID の接頭辞は `ios/project.yml` の `DEVELOPMENT_TEAM` / `BUNDLE_PREFIX`

## 秘密情報

- Claude API のキーをリポジトリ、PR、Issue、ログに残さない。アプリ内で入力して Keychain に保存する想定
- 話した内容（認識結果）は個人的な内容を含む。本番の機能では、共有ログに認識結果を平文で残さない（PoC のログは検証用）

## 手作業の頼み方

ユーザーにお願いする手作業は、ターミナルにコピペで実行できるコマンドの形で出す。長いコマンドは貼り付け時に改行が入りやすいので短く分ける。画面でしかできない操作（Xcode の Signing & Capabilities、iPhone の設定など）は、その旨を書いて画面の手順で書く。
