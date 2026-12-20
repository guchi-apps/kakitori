#!/usr/bin/env bash
# 署名なしで作ったアーカイブに App Group の権限を付け、書き出した IPA に残っているかを確かめる（#51）。
# ios-testflight.yml が使う（codesign を使うので macOS でだけ動く）。
#
#   ios/scripts/entitlements.sh sign <.xcarchive> <BUNDLE_PREFIX>   # 書き出しの前
#   ios/scripts/entitlements.sh verify <.ipa> <BUNDLE_PREFIX>       # アップロードの前
#
# 署名の無いアーカイブには entitlements が入らず、-exportArchive の署名にも引き継がれない。
# そのため中身から順（拡張 → 本体）にアドホック署名して entitlements を持たせる。
# 配布用の署名は、このあとの -exportArchive がクラウド署名でやり直す。
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY='com.apple.security.application-groups'

die() {
  echo "::error::$*" >&2
  exit 1
}

usage() {
  echo "使い方: $0 sign <.xcarchive> <BUNDLE_PREFIX> | verify <.ipa> <BUNDLE_PREFIX>" >&2
  exit 2
}

[ $# -eq 3 ] || usage
ACTION="$1"
TARGET="$2"
PREFIX="$3"
[ -n "$PREFIX" ] || usage

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 本体の .app が1つだけあることを確かめて返す
find_app() {
  local apps=("$1"/*.app)
  [ "${#apps[@]}" -eq 1 ] && [ -d "${apps[0]}" ] || die "$1 に .app が1つだけある状態ではありません"
  printf '%s' "${apps[0]}"
}

# sign_one <バンドル> <entitlements の元ファイル>
sign_one() {
  local out
  out="$WORK/$(basename "$2")"
  sed "s/\$(BUNDLE_PREFIX)/$PREFIX/g" "$2" > "$out"
  # 文字としての「$(」を探すので、展開させない
  # shellcheck disable=SC2016
  if grep -qF '$(' "$out"; then
    die "$2 に展開できない変数があります"
  fi
  codesign --force --sign - --entitlements "$out" "$1"
}

# verify_one <バンドル>
verify_one() {
  local name
  name="$(basename "$1")"
  codesign -d --entitlements - --xml "$1" > "$WORK/actual.plist" 2>/dev/null || die "$name の署名を読めません"
  python3 -I - "$WORK/actual.plist" "$KEY" "group.${PREFIX}" <<'PY' || die "$name に App Group（group.${PREFIX}）の権限がありません"
import plistlib, sys

path, key, group = sys.argv[1:]
with open(path, "rb") as f:
    data = f.read()
sys.exit(0 if data and group in plistlib.loads(data).get(key, []) else 1)
PY
  echo "OK: $name に group.${PREFIX} があります"
}

case "$ACTION" in
  sign)
    APP="$(find_app "$TARGET/Products/Applications")"
    [ -d "$APP/PlugIns/Keyboard.appex" ] || die "キーボード拡張（PlugIns/Keyboard.appex）がアーカイブにありません"
    sign_one "$APP/PlugIns/Keyboard.appex" "$IOS_DIR/Keyboard/Keyboard.entitlements"
    sign_one "$APP" "$IOS_DIR/App/App.entitlements"
    verify_one "$APP/PlugIns/Keyboard.appex"
    verify_one "$APP"
    ;;
  verify)
    [ -f "$TARGET" ] || die "IPA がありません: $TARGET"
    unzip -q "$TARGET" -d "$WORK/ipa"
    APP="$(find_app "$WORK/ipa/Payload")"
    [ -d "$APP/PlugIns/Keyboard.appex" ] || die "キーボード拡張（PlugIns/Keyboard.appex）が IPA にありません"
    for bundle in "$APP/PlugIns"/*.appex "$APP"; do
      verify_one "$bundle"
    done
    ;;
  *) usage ;;
esac
