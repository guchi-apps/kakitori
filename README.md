# kakitori

話した言葉を書き取り、整えて入力する iOS の音声入力キーボード。

## 目指すもの

- 文字入力中のどのアプリでも、キーボードを切り替えて話せば文字が入る
- アプリへの切り替えは無し。マイクは話している間だけ使う
- 音声認識は端末内（Apple の音声認識）で行い、認識結果を Claude API で整える（フィラーの削除、句読点、言い直しの反映）
- 自分用。App Store には出さず、TestFlight で配布する

整形に使うモデルとプロンプトは [`eval/README.md`](eval/README.md) で決めた（Claude Sonnet 5.5）。

## 現状

検証用コード（PoC）を `ios/` に置いてある。実機で、キーボード内の見えない `WKWebView` で `getUserMedia` を使って録音し、端末内で文字起こしして入力するところまで確かめた。結果と経緯は [`ios/POC-RESULTS.md`](ios/POC-RESULTS.md) にある。

名前は kakitori に揃えてある（Bundle ID は `com.guchi.kakitori`、キーボードは `.keyboard`）。録音はキーボード内の方式だけを使う。

キーボードには、認識途中の文字を出す帯・直前の入力の取り消し・空白・削除・改行・キーボード切り替えがある。マイクが開いた時点で、振動とボタンの色で知らせる。
認識結果は Claude API で整えてから入力する。本体アプリの「整形（Claude API）」で自分の API キーを保存すると使える（オン・オフも切り替えられる）。オンのときは認識した文字（音声は送らない）が Anthropic へ送られ、API の利用料がかかる。3秒以内に返らない・通信や API のエラー・キーが無いときは、認識結果をそのまま入力する。文が変わったときは「整形前に戻す」で認識結果に置き換えられる。整形を待つ間に入力欄やカーソル位置が変わったときは自動で入れず、「ここに入力」を出す。

本体アプリは、API キーの保存、話し方（タップで開始・停止／長押し）の選択、権限のリクエスト、キーボードの追加手順、ログ表示を持つ。

## ビルド（Mac）

開発の進め方（ブランチ・検証コマンド）は [CLAUDE.md](CLAUDE.md) を参照。

```bash
brew install xcodegen
cd ios && xcodegen && open Kakitori.xcodeproj
```

`.xcodeproj` は `ios/project.yml` から生成するため、リポジトリには入れない。

iPhone への反映（リリース）は CLAUDE.md の「リリース」を参照。IssueDeck の画面で公開すると `ios-testflight.yml` が TestFlight の内部テストグループへ配布する。急ぐときや TestFlight を通さず試すときは、Mac mini で `ios/scripts/install-on-iphone.sh` を実行する。
