#!/usr/bin/env bash
# サブPCの作業ツリーの ios/ を Tailscale 越しに Mac へ送り、署名なしでビルドできるか確かめる。
# サブPCに Xcode が無いため、Swift の変更をコミットする前に「コンパイルが通るか」を見る用途。
# 署名・アーカイブ・TestFlight へのアップロードはしない（それは Mac mini の画面の Xcode。#3）。
#
#   ios/scripts/remote-build-check.sh
#
# 環境変数（すべて任意）:
#   MAC_HOST      SSH先（既定 guchimac-mini）。`local` を指定すると SSH せずこの機でビルドする
#   MAC_WORK_DIR  Mac 上の作業ディレクトリ（既定 /tmp/kakitori-ios-build-check）。毎回この中身を置き換える
#
# Mac 自身（uname -s が Darwin）で実行したときは、MAC_HOST が未指定なら SSH せずにその場でビルドする。
#
# .xcodeproj はコミットしていないので、Mac 側で ios/project.yml から xcodegen で生成してからビルドする。
# スキーム名は project.yml の `name:` から取る（ターゲット名を変えても直さなくてよいように）。
#
# 実機での動作（マイク・キーボードからの入力・TestFlight からの起動）はここでは確かめられない。
set -euo pipefail

WORK_DIR="${MAC_WORK_DIR:-/tmp/kakitori-ios-build-check}"
IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT_NAME="$(sed -n 's/^name:[[:space:]]*//p' "$IOS_DIR/project.yml" | head -n 1 | tr -d '"'"'"'')"
if [ -z "$PROJECT_NAME" ]; then
  echo "ios/project.yml から name を読めませんでした。" >&2
  exit 1
fi

if [ "${MAC_HOST:-}" = "local" ] || { [ -z "${MAC_HOST:-}" ] && [ "$(uname -s)" = "Darwin" ]; }; then
  LOCAL=1
else
  LOCAL=0
  HOST="${MAC_HOST:-guchimac-mini}"
fi

# SSH 先の実行シェルは Mac の既定ログインシェル（zsh）の非対話モードで、Homebrew の PATH が入らない。
# xcodegen を見つけられるよう明示する。終了コードをパイプで隠さないよう、ログはファイルへ出す。
# 出力先（DerivedData）は作業ディレクトリ内に閉じる。iCloud Drive の中に置くと codesign が失敗するため。
# Xcode は Mac 側の xcode-select で決まる（Xcode 27 へ上げたら Mac mini で `sudo xcode-select -s` する。#72）。
# 使った版がログで分かるよう、先頭に出す。
BUILD_CMD="export PATH=/opt/homebrew/bin:/usr/local/bin:\$PATH; xcodebuild -version | tr '\\n' ' '; xcrun --sdk iphonesimulator --show-sdk-version; cd '$WORK_DIR/ios' && { xcodegen --quiet && xcodebuild \
  -project '$PROJECT_NAME.xcodeproj' -scheme '$PROJECT_NAME' -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath '$WORK_DIR/DerivedData' \
  CODE_SIGNING_ALLOWED=NO build > '$WORK_DIR/build.log' 2>&1; rc=\$?; tail -n 8 '$WORK_DIR/build.log'; exit \$rc; }"

if [ "$LOCAL" = 1 ]; then
  mkdir -p "$WORK_DIR/ios"
  rsync -a --delete --exclude build --exclude DerivedData --exclude '*.xcodeproj' "$IOS_DIR/" "$WORK_DIR/ios/"
  bash -c "$BUILD_CMD"
else
  # 変数はこちら側で展開して送る（意図どおり）
  # shellcheck disable=SC2029
  ssh "$HOST" "mkdir -p '$WORK_DIR'"
  rsync -az --delete --exclude build --exclude DerivedData --exclude '*.xcodeproj' "$IOS_DIR/" "$HOST:$WORK_DIR/ios/"
  # shellcheck disable=SC2029
  ssh "$HOST" "$BUILD_CMD"
fi
