#!/usr/bin/env bash
# Mac mini 用。develop の先頭を署名付きで実機向けにビルドして iPhone に入れ、実機で確かめてから
# develop→main のリリース PR をマージし、vX.Y.Z のタグを打つ。
# 「main にある版＝iPhone に入れて確かめた版」を保つための唯一の入口（前例は旧 guchi-apps/aide-ios）。
#
#   ios/scripts/xcode-release.sh [<iPhoneのデバイスID>]
#
# 流れ: 作業ツリーが空か確認 → develop を --ff-only で取り込む → ビルド対象の SHA を表示
#       → develop の version.json が main より新しい（バンプ済み）か確認
#       → xcodegen → xcodebuild で実機向けにビルド（MARKETING_VERSION を version.json に揃える）
#       → devicectl でインストール・起動 → 実機確認（release と入力）
#       → develop が先へ進んでいなければリリース PR を作り、CI を待ってマージ → タグ
#
# 前提: Mac mini の画面の Xcode で一度ビルドして署名プロファイルを作ってあること（#3）。
# SSH 越しの xcodebuild からは Xcode のアカウントが見えず、プロファイルを新しく作れない。
set -euo pipefail

# git merge がこのスクリプト自身を書き換えても、実行中のコードを読み替えない。
if [ "${KAKITORI_RELEASE_LOADED:-0}" != 1 ]; then
  export KAKITORI_RELEASE_LOADED=1
  exec bash -c "$(cat "$0")" "$0" "$@"
fi

REPO="guchi-apps/kakitori"

die() {
  echo "中止: $*" >&2
  exit 1
}

# SSH の非対話シェルには Homebrew の PATH が入らない。
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

for cmd in git gh jq xcodegen xcodebuild xcrun python3; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd が見つかりません（このスクリプトは Mac mini 用です。xcodegen は brew install xcodegen）"
done

usage() {
  echo "使い方: ios/scripts/xcode-release.sh [<iPhoneのデバイスID>]" >&2
  echo "デバイスIDを省略すると、接続中の iPhone が1台ならそれを使い、複数台なら番号で選びます。" >&2
  echo "デバイスIDは xcrun devicectl list devices で確認できます。" >&2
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
      [ -t 0 ] || die "対象を1台に絞れません。ios/scripts/xcode-release.sh <デバイスID> で指定してください"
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

# .xcodeproj は ios/project.yml から生成し、コミットしない（.gitignore 済み）ので、
# Xcode で開いて生成物が変わっても作業ツリーは汚れない。
[ -z "$(git status --short)" ] || {
  git status --short >&2
  die "未コミットの変更があります。差分を見て取り込むか退避してから再実行してください"
}

git fetch origin develop main
git switch develop
git merge --ff-only origin/develop \
  || die "develop を --ff-only で取り込めませんでした。Mac 側に origin と分岐したコミットがあります"

SHA="$(git rev-parse HEAD)"
SHORT="$(git rev-parse --short HEAD)"
echo "ビルド対象: develop @ ${SHA}（${SHORT}）"

if [ "$(git rev-list --count origin/main..origin/develop)" = "0" ]; then
  die "develop に main へ未反映の変更がありません（main は既に $(git rev-parse --short origin/main)）"
fi

# 共有ワークフロー由来の release-main/* を head にするリリース PR が残っていたら止まる。
OPEN_HEADS="$(gh pr list --repo "$REPO" --base main --state open --json headRefName --jq '.[].headRefName')"
if grep -q '^release-main/' <<<"$OPEN_HEADS"; then
  die "release-main/* を head に持つリリース PR が開いています。閉じてから再実行してください"
fi

# バンプ PR を develop へマージして版を確定させてから、その先頭をビルドする。
valid_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}
VERSION="$(jq -r '.version // empty' version.json 2>/dev/null || true)"
valid_version "$VERSION" || die "version.json の version が x.y.z 形式ではありません（'$VERSION'）"
MAIN_VERSION="$(git show origin/main:version.json 2>/dev/null | jq -r '.version // empty' 2>/dev/null || true)"
MAIN_VERSION="${MAIN_VERSION:-0.0.0}"
valid_version "$MAIN_VERSION" || die "main の version.json の version が x.y.z 形式ではありません（'$MAIN_VERSION'）"
if [ "$VERSION" = "$MAIN_VERSION" ] || \
  [ "$(printf '%s\n%s\n' "$MAIN_VERSION" "$VERSION" | sort -V | tail -n1)" != "$VERSION" ]; then
  die "develop のバージョン（${VERSION}）が main（${MAIN_VERSION}）より新しくありません。gh workflow run release-develop-to-main.yml --repo $REPO でバンプ PR を作り、develop へマージしてから再実行してください"
fi
TAG="v$VERSION"
if git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1; then
  die "タグ $TAG は既にあります。version.json を確認してください"
fi
echo "バージョン: ${VERSION}（main は ${MAIN_VERSION}）"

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

# ターゲット名・スキーム名は project.yml の name: から取る（#2 で名前を変えても直さなくてよいように）。
NAME="$(sed -n 's/^name:[[:space:]]*//p' ios/project.yml | head -n 1 | tr -d '"'"'"'')"
[ -n "$NAME" ] || die "ios/project.yml から name を読めませんでした"

echo "xcodegen で ${NAME}.xcodeproj を作ります..."
(cd ios && xcodegen --quiet) || die "xcodegen に失敗しました（main は未変更）"

# 出力先は iCloud Drive の外（mktemp）。中に置くと codesign が detritus で失敗する。
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kakitori-release.XXXXXX")"
trap 'rm -rf -- "$BUILD_DIR"' EXIT
LOG="$BUILD_DIR/build.log"
echo "署名付きの実機向けビルドを開始します（ログ: $LOG）..."
if ! xcodebuild \
  -project "ios/$NAME.xcodeproj" \
  -scheme "$NAME" \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  MARKETING_VERSION="$VERSION" \
  build >"$LOG" 2>&1; then
  tail -n 30 "$LOG" >&2
  die "ビルドに失敗しました。署名で止まったときは、Mac mini の画面の Xcode で一度ビルドしてプロファイルを作ってください（main は未変更）"
fi

APP_PATH="$BUILD_DIR/DerivedData/Build/Products/Debug-iphoneos/$NAME.app"
[ -d "$APP_PATH" ] || die "ビルド済みの $NAME.app が見つかりません（main は未変更）"
plist() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist"
}
BUNDLE_ID="$(plist "$APP_PATH" CFBundleIdentifier)"
[ "$(plist "$APP_PATH" CFBundleShortVersionString)" = "$VERSION" ] \
  || die "ビルドしたアプリのバージョンが version.json（${VERSION}）と一致しません（main は未変更）"
# キーボード拡張が入っていて、版番号が本体と揃っているか。
APPEX_COUNT=0
for appex in "$APP_PATH"/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  APPEX_COUNT=$((APPEX_COUNT + 1))
  [ "$(plist "$appex" CFBundleShortVersionString)" = "$VERSION" ] \
    || die "$(basename "$appex") のバージョンが ${VERSION} ではありません（main は未変更）"
done
[ "$APPEX_COUNT" -ge 1 ] || die "キーボード拡張（PlugIns/*.appex）が入っていません（main は未変更）"

echo "iPhone にインストールします（${BUNDLE_ID}）..."
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH" \
  || die "iPhone へのインストールに失敗しました（main は未変更）"
echo "iPhone でアプリを起動します..."
xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" \
  || die "アプリの起動に失敗しました。iPhone のロック解除などを確認してください（main は未変更）"

echo "インストールした develop: $SHA（${VERSION}）"
echo "iPhone で、メモなどの入力欄でキーボードを切り替えて話し、文字が入るか確かめてください。"
read -r -p "確かめられたら release と入力（中止は Ctrl-C）: " CONFIRM
[ "$CONFIRM" = release ] || die "実機での確認が済んでいないためリリースしません（main は未変更）"

git fetch origin develop main
[ "$(git rev-parse origin/develop)" = "$SHA" ] \
  || die "develop が先へ進んでいます（origin/develop=$(git rev-parse --short origin/develop)）。iPhone に入れた版（${SHORT}）とずれるためマージしません。再実行して入れ直してください"
[ -z "$(git status --short)" ] || {
  git status --short >&2
  die "ビルド後に作業ツリーが変わっています。iPhone に入れた版がコミット $SHORT と一致しない可能性があります"
}

PR="$(gh pr list --repo "$REPO" --base main --head develop --state open --json number --jq '.[0].number // empty')"
if [ -z "$PR" ]; then
  PR_URL="$(gh pr create --repo "$REPO" --base main --head develop \
    --title "リリース ${TAG}: develop → main（${SHORT}）" \
    --body "iPhone にインストールして確かめた版（develop @ ${SHA}、${TAG}）を main へ反映するリリース PR です。\`ios/scripts/xcode-release.sh\` が作成し、実機での確認後にマージします。")"
  PR="${PR_URL##*/}"
  echo "リリース PR を作成しました: $PR_URL"
else
  echo "既存のリリース PR を使います: #$PR"
fi
[ "$(gh pr view "$PR" --repo "$REPO" --json headRefOid --jq .headRefOid)" = "$SHA" ] \
  || die "リリース PR #$PR の head が $SHORT と一致しません"

echo "リリース PR #$PR の CI の完了を待ちます..."
# PR 作成直後はチェックがまだ登録されず gh pr checks が失敗するので、登録されるまで最大約2分待つ。
for _ in $(seq 1 12); do
  [ "$(gh pr view "$PR" --repo "$REPO" --json statusCheckRollup --jq '.statusCheckRollup | length')" != "0" ] && break
  sleep 10
done
gh pr checks "$PR" --repo "$REPO" --watch --fail-fast \
  || die "CI が成功していません。原因を直して develop へ入れ、再実行してください"

gh pr merge "$PR" --repo "$REPO" --merge --match-head-commit "$SHA"

git fetch origin main
MAIN_SHA="$(git rev-parse origin/main)"
gh api "repos/$REPO/git/refs" -f ref="refs/tags/$TAG" -f sha="$MAIN_SHA" >/dev/null \
  || die "main へのマージは済みましたが、タグ $TAG を作れませんでした。gh api repos/$REPO/git/refs -f ref=refs/tags/$TAG -f sha=$MAIN_SHA で作ってください"
echo
echo "完了: main @ $(git rev-parse --short origin/main)（iPhone に入れた develop @ $SHORT を含む）・タグ $TAG"
