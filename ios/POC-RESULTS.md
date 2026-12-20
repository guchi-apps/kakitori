# TypelessPoC

> **これは PoC 時点の検証の記録。** 以下の「構成」「使い方」と `TypelessPoC` / `com.guchi.typelesspoc` という名前は当時のもの。#2 で名前を kakitori に揃え、Web 方式以外（PiP で待機・マイク常時オン・「アプリ経由」ボタン）のコードは削除した。当時のコードは `git log` のコミット `638c8b8` にある。

> **注記の対象（2026-12-20 に追記）**: 「構成」「使い方」の「アプリ経由」・PiP・`openURL` の記述は、いずれも削除済みのコードを指す。「Web 方式の注意点」の初回起動・途中結果の記述も今は古い。「未解決・次にやること」は解消済みの項目を外し、その内容は「解消済み」の節に移した。

Typeless 風の音声入力キーボード（アプリを切り替えずに、話している間だけマイクがオンになる）を iOS で作れるかを確かめるための検証用コード。

**結論: 作れる。** キーボード拡張の中に見えない `WKWebView` を置き、`getUserMedia` でマイクを使う方式（以下「Web 方式」）で、本体アプリを動かさずに録音・文字起こし・入力までできた。

## 検証結果（2026-12-20、iPhone 15・iOS 実機）

| 方式 | アプリ切り替え | 待機中のマイク | 結果 |
|---|---|---|---|
| **Web 方式**（キーボード内の `WKWebView` + `getUserMedia`） | 無し（本体アプリも不要） | オフ（オレンジ表示は話している間だけ） | ✅ 5/5 回成功。起動は初回約 1.2 秒、2 回目以降約 0.24 秒 |
| PiP で待機（本体アプリ） | 無し | オフ | ✅ 4/4 回成功。ただし PiP の小窓が出る |
| マイク常時オン（本体アプリ） | 無し | オン（オレンジ表示が出続ける） | ✅ |
| 無音再生でバックグラウンド待機し、録音時にマイクを開く（本体アプリ） | 無し | オフ | ❌ 毎回失敗 |
| 上と同じだが、フォアグラウンドで一度マイクを開いて pause / stop しておく | 無し | オフ | ❌ 毎回失敗（PiP が無いと効果なし） |
| 本体アプリが止まっているとき、キーボードからアプリを開いて録音 | 有り | — | ✅ 起動と録音はできる |
| 開いたあと元のアプリへ自動で戻る（非公開 API） | — | — | ❌ 戻り先が記録されず失敗（画面左上の「◀ 元のアプリ」も出ない） |

### わかったこと

- **バックグラウンドに入ったアプリは、新しくマイクを開けない。** 無音再生でアプリを生かし、音声セッションが有効なままでも、`AVAudioEngine`・`AudioQueue`・`AVAudioRecorder` のすべてで録音開始が `com.apple.coreaudio.avfaudio 2003329396`（FourCC `'what'`）で拒否された。音声エンジンを 1 つにまとめても、フォアグラウンドで一度マイクを開いておいても同じだった。
- **PiP の小窓が出ていれば、バックグラウンドからでもマイクを開ける。** 上の失敗と同じ状態でも、`AVPictureInPictureController`（`AVSampleBufferDisplayLayer` に状態の文字を流す）を出していれば成功した。Typeless も iOS 版 V1.9.0（2026-06-08）では PiP 方式を使っていた。
- **Web 方式なら PiP も本体アプリも要らない。** `getUserMedia` の録音は WebKit 自身のプロセスで行われるため、キーボード拡張のマイク制限にかからない。Raycast の iOS キーボードが 2026 年 11 月に使い始めた方法で、今の Typeless（PiP の設定が無く、待機中はマイクがオフで、話す間だけオレンジ表示が出る）の動きとも一致する。ただし Typeless が実際にこの方式を使っているかは確認できていない。

### Web 方式の注意点

- 公開 API だけで作れるが、Apple が想定していない使い方。今後の iOS のアップデートで塞がれる可能性や、App Store の審査で問題になる可能性が指摘されている。
- キーボードのフルアクセスが必要。マイクと音声認識の許可は、本体アプリで一度取ったものが使われる（キーボードの Info.plist にも利用目的の説明文が要る）。
- `WKWebView` は画面から外したり隠したりすると止まるので、1×1 pt・透明度 0.01 で表示中のビューに置いておく。
- `getUserMedia` は安全なオリジンでしか使えないので、HTML は `https://` のベース URL で読み込む（実際には通信しない）。
- 初回の起動に約 1.2 秒かかり、話し始めが欠けることがある（その後、キーボードを開いた時点で準備する対策を入れた。下の「解消済み」を参照）。
- 本体アプリと違い、キーボード拡張はメモリの上限が小さい。長い録音やサーバーでの文字起こしは試していない。

## 構成

- `Keyboard/` キーボード拡張（UIKit）
  - `KeyboardViewController.swift` 「🎙 話す」（Web 方式・主役）と「アプリ経由」（予備）のボタン、結果の入力
  - `WebAudioCapture.swift` 見えない `WKWebView` で録音し、16 kHz の PCM を返す。[stephancill/ios-keyboard-dictation](https://github.com/stephancill/ios-keyboard-dictation)（MIT License, Copyright (c) 2026 Stephan Cilliers）から取り込んだもの
- `App/` 本体アプリ（SwiftUI）。権限のリクエスト、ログの表示、予備の録音方式（PiP で待機・マイク常時オン）
- `Shared/` 両方で使う定数、App Group の共有ログ、Darwin Notification
- `project.yml` XcodeGen の設定（`.xcodeproj` はここから生成する）

非公開 API を使っている箇所（自分用の検証のみ。App Store 提出には使わない）:

- `Keyboard/KeyboardViewController.swift` の `openURL(_:)`: 予備の「アプリ経由」で、アプリが止まっているときにキーボードからアプリを開く

## 使い方

1. 本体アプリを開き、「権限をリクエスト（マイク・音声認識）」で許可する
2. 設定 → 一般 → キーボード → キーボード → 新しいキーボードを追加 で TypelessPoC を追加し、フルアクセスをオンにする
3. メモなどのアプリで TypelessPoC キーボードに切り替え、「🎙 話す」で録音し、もう一度押して止める。文字起こしの結果が入力される

予備の「アプリ経由」を使うときは、本体アプリで待機方式を選んで「待機を開始」を押してからホームに戻る。

ログは本体アプリの画面で見られる。Mac につないだ状態なら、次のコマンドで取り出せる（`<UDID>` は `xcrun devicectl list devices` で確認）。

```
xcrun devicectl device copy from --device <UDID> --domain-type appGroupDataContainer --domain-identifier group.com.guchi.typelesspoc --source Library/Preferences --destination ./log
```

## 未解決・次にやること

- 長い録音、サーバー側での文字起こし（キーボード拡張のメモリ上限の確認）
- 元のアプリへの自動戻り（今の方法では不可。Typeless 等がどう戻しているかは未調査）

## 解消済み（2026-12-20 に確認）

`develop` のコード（`ios/Keyboard/`）を読んで確かめた。

- 予備の「アプリ経由」で、結果が 2 回入力されることがある不具合: 「アプリ経由」ごと削除した（`2b678a1`、#2）。
- Web 方式の初回起動の遅さへの対策: キーボードの表示時に `WKWebView` を準備する（`WebAudioCapture.swift` の `attach(to:)`）。準備が終わるまで押すと「準備中です」と返し、マイクが開いてから「話してOK」を出す（`KeyboardViewController.swift` の `startRecording()` と `webCaptureStarted()`）。起動に何秒かかるかは計り直していない。
- 話している途中の文字起こし結果: 途中結果を帯に表示する（`shouldReportPartialResults = true`、`KeyboardViewController.swift` の `render()` の `.recording`）。入力欄へ入るのは、今も止めたあとにまとめてになっている。
