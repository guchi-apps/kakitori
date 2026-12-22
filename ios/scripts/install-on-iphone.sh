#!/usr/bin/env bash
# Mac mini 用。公開済みの版（既定は origin/main の先頭）を署名付きで実機向けにビルドし、iPhone に入れて起動する。
# main へのマージは IssueDeck の画面が行う。このスクリプトは
# git の状態を何も変えない（PR・マージ・タグ・push をしない）。
#
#   ios/scripts/install-on-iphone.sh [<iPhoneのデバイスID>]
#   KAKITORI_REF=<SHA> ios/scripts/install-on-iphone.sh      # 過去の版を入れ直すとき（タグ・SHA・ブランチ）
#
#   TestFlight の配布に成功した版には v<版> のタグが付くので、KAKITORI_REF=v0.7.0 のように指定できる。
#   タグの無い版（v0.5.0 以前と、配布に失敗した版）は SHA で指定する。版ごとの SHA は次で調べる。
#     git log origin/main --first-parent --format='%h %cs %s' -- version.json
#   ブランチ名は origin の同名ブランチの先頭を使う（手元の古いローカルブランチは使わない）。
#
# 作業ツリーには触らない。指定の版を一時ディレクトリへ git worktree で取り出してビルドする。
#
# 署名: 署名プロファイルが無ければ -allowProvisioningUpdates で Xcode が作る（App ID・App Group の登録を含む）。
# SSH ではキーチェーンがロックされていると Xcode のアカウントが見えず No Accounts になるので、先に解除する（下で行う）。
set -euo pipefail

die() {
  echo "中止: $*" >&2
  exit 1
}

# SSH の非対話シェルには Homebrew の PATH が入らない。
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

for cmd in git jq xcodegen xcodebuild xcrun python3; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd が見つかりません（このスクリプトは Mac mini 用です。xcodegen は brew install xcodegen）"
done

# 使う Xcode は xcode-select（または DEVELOPER_DIR）で決まる。2027年4月以降の TestFlight アップロードは
# iOS 27 SDK（Xcode 27 以降）が必須（ITMS-90725。#72）。実機への直接インストールでは必須ではない。
echo "Xcode: $(xcodebuild -version | tr '\n' ' ')/ iphoneos SDK $(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo '不明')"

usage() {
  echo "使い方: ios/scripts/install-on-iphone.sh [<iPhoneのデバイスID>]" >&2
  echo "デバイスIDを省略すると、接続中の iPhone が1台ならそれを使い、複数台なら番号で選びます。" >&2
  echo "版は KAKITORI_REF で指定できます（既定 origin/main）。" >&2
  exit 2
}

# 接続中の iPhone（実機で、USB かローカルネットワークでつながっているもの）を
# 「Identifier<TAB>名前」で1行ずつ出す。
list_iphones() {
  local json status
  json="$(mktemp "${TMPDIR:-/tmp}/kakitori-devices.XXXXXX")"
  if ! xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1; then
    rm -f -- "$json"
    return 1
  fi
  status=0
  python3 - "$json" <<'PY' || status=$?
import json, sys
with open(sys.argv[1]) as f:
    devices = json.load(f).get("result", {}).get("devices", [])
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    if hw.get("deviceType") != "iPhone":
        continue
    if hw.get("reality", "physical") != "physical":
        continue
    if not conn.get("transportType"):
        continue
    if conn.get("tunnelState") == "unavailable":
        continue
    name = d.get("deviceProperties", {}).get("name", "")
    print(f"{d.get('identifier', '')}\t{name}")
PY
  rm -f -- "$json"
  return "$status"
}

DEVICE_NAME=""
case "$#" in
  0)
    DEVICES="$(list_iphones)" || die "接続中の iPhone を調べられませんでした。xcrun devicectl list devices が動くか確認するか、デバイスIDを引数で指定してください"
    COUNT="$(printf '%s' "$DEVICES" | grep -c . || true)"
    if [ "$COUNT" = "0" ]; then
      die "接続中の iPhone が見つかりません。USB 接続・ペアリング・ロック解除を確認してください"
    elif [ "$COUNT" != "1" ]; then
      echo "接続中の iPhone が複数あります:" >&2
      i=0
      while IFS=$'\t' read -r id name; do
        i=$((i + 1))
        echo "  ${i}) ${name}（${id}）" >&2
      done <<<"$DEVICES"
      [ -t 0 ] || die "対象を1台に絞れません。ios/scripts/install-on-iphone.sh <デバイスID> で指定してください"
      read -r -p "インストール先の番号を入力（1-${COUNT}、中止は Ctrl-C）: " CHOICE
      case "$CHOICE" in
        '' | *[!0-9]*) die "番号が正しくありません: ${CHOICE}" ;;
      esac
      [ "$CHOICE" -ge 1 ] && [ "$CHOICE" -le "$COUNT" ] || die "番号が範囲外です: ${CHOICE}"
      DEVICES="$(printf '%s\n' "$DEVICES" | sed -n "${CHOICE}p")"
    fi
    IFS=$'\t' read -r DEVICE_ID DEVICE_NAME <<<"$DEVICES"
    [ -n "$DEVICE_ID" ] || die "デバイスIDを取得できませんでした。引数で指定してください"
    ;;
  1)
    [ -n "$1" ] || usage
    DEVICE_ID="$1"
    ;;
  *)
    usage
    ;;
esac

cd "$(git rev-parse --show-toplevel)"

REF="${KAKITORI_REF:-origin/main}"
git fetch --quiet --prune --tags origin || die "origin から取得できませんでした"
# ブランチ名のままだと手元の古いローカルブランチに解決するので、origin 側に読み替える（同名のタグはタグを優先）。
if [ "$REF" != "HEAD" ] && ! git show-ref --verify --quiet "refs/tags/$REF"; then
  if git show-ref --verify --quiet "refs/remotes/origin/$REF"; then
    REF="origin/$REF"
  elif git show-ref --verify --quiet "refs/heads/$REF"; then
    echo "注意: ブランチ '$REF' は origin に無いため、手元のローカルブランチを使います" >&2
  fi
fi
SHA="$(git rev-parse --verify --quiet "${REF}^{commit}")" || die "版 '$REF' が見つかりません"
SHORT="$(git rev-parse --short "$SHA")"

VERSION="$(git show "$SHA:version.json" 2>/dev/null | jq -r '.version // empty' 2>/dev/null || true)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$REF の version.json の version が x.y.z 形式ではありません（'$VERSION'）"
TAGS="$(git tag --points-at "$SHA" | tr '\n' ' ')"
echo "ビルド対象: ${REF} @ ${SHORT}（version.json: ${VERSION}${TAGS:+、タグ: ${TAGS% }}）"

if [ -n "$DEVICE_NAME" ]; then
  echo "対象端末: ${DEVICE_NAME}（${DEVICE_ID}）"
else
  echo "対象端末: $DEVICE_ID"
fi

# SSH からは署名用のキーチェーンがロックされたまま。ログインパスワードを聞かれる。
if [ -n "${SSH_CONNECTION:-}" ]; then
  echo "キーチェーンのロックを解除します（Mac のログインパスワード）"
  security unlock-keychain "$HOME/Library/Keychains/login.keychain-db" \
    || die "キーチェーンのロックを解除できませんでした"
fi

# 出力先は iCloud Drive の外（mktemp）。中に置くと codesign が detritus で失敗する。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kakitori-install.XXXXXX")"
cleanup() {
  git worktree remove --force "$WORK/src" >/dev/null 2>&1 || true
  rm -rf -- "$WORK"
}
trap cleanup EXIT
git worktree add --quiet --detach "$WORK/src" "$SHA" || die "git worktree を作れませんでした"

# ターゲット名・スキーム名は project.yml の name: から取る（名前を変えても直さなくてよいように）。
NAME="$(sed -n 's/^name:[[:space:]]*//p' "$WORK/src/ios/project.yml" | head -n 1 | tr -d '"'"'"'')"
[ -n "$NAME" ] || die "ios/project.yml から name を読めませんでした"

echo "xcodegen で ${NAME}.xcodeproj を作ります..."
(cd "$WORK/src/ios" && xcodegen --quiet) || die "xcodegen に失敗しました"

LOG="$WORK/build.log"
echo "署名付きの実機向けビルドを開始します..."
if ! xcodebuild \
  -project "$WORK/src/ios/$NAME.xcodeproj" \
  -scheme "$NAME" \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$WORK/DerivedData" \
  -allowProvisioningUpdates \
  MARKETING_VERSION="$VERSION" \
  build >"$LOG" 2>&1; then
  tail -n 30 "$LOG" >&2
  die "ビルドに失敗しました。署名で止まったときは、Xcode に Apple アカウントでサインインしているか確認してください"
fi

APP_PATH="$WORK/DerivedData/Build/Products/Debug-iphoneos/$NAME.app"
[ -d "$APP_PATH" ] || die "ビルド済みの $NAME.app が見つかりません"
plist() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist"
}
BUNDLE_ID="$(plist "$APP_PATH" CFBundleIdentifier)"
[ "$(plist "$APP_PATH" CFBundleShortVersionString)" = "$VERSION" ] \
  || die "ビルドしたアプリのバージョンが version.json（${VERSION}）と一致しません"
# キーボード拡張が入っていて、版番号が本体と揃っているか。
APPEX_COUNT=0
for appex in "$APP_PATH"/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  APPEX_COUNT=$((APPEX_COUNT + 1))
  [ "$(plist "$appex" CFBundleShortVersionString)" = "$VERSION" ] \
    || die "$(basename "$appex") のバージョンが ${VERSION} ではありません"
done
[ "$APPEX_COUNT" -ge 1 ] || die "キーボード拡張（PlugIns/*.appex）が入っていません"

echo "iPhone にインストールします（${BUNDLE_ID}）..."
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH" \
  || die "iPhone へのインストールに失敗しました"
echo "iPhone でアプリを起動します..."
xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" \
  || die "アプリの起動に失敗しました。iPhone のロック解除などを確認してください"

echo
echo "完了: ${REF} @ ${SHORT}（${VERSION}）を iPhone に入れました。"
echo "メモなどの入力欄でキーボードを切り替えて話し、文字が入るか確かめてから、IssueDeck の画面で稼働確認を記録してください。"
