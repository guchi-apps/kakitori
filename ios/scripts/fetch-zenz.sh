#!/usr/bin/env bash
# ニューラル変換の重み（zenz v3.1、CC BY-SA 4.0）を取得して、指定のディレクトリへ置く（#248）。
# 約 95 MB あるので Git には入れず、版（コミット）と SHA-256 を固定して Hugging Face から取る。
# キーボード拡張のビルドの後（署名の前）に ios/project.yml から呼ぶ。取得した分は使い回す。
#
#   ios/scripts/fetch-zenz.sh <置き先のディレクトリ>
#
# 環境変数（任意）: ZENZ_CACHE_DIR  取得した重みの置き場（既定 ~/Library/Caches/kakitori-zenz）
set -euo pipefail

DEST="${1:?置き先のディレクトリを指定してください}"
CACHE="${ZENZ_CACHE_DIR:-$HOME/Library/Caches/kakitori-zenz}"
mkdir -p "$CACHE" "$DEST"

sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1
}

# fetch <名前> <リポジトリ> <コミット> <SHA-256>
fetch() {
  local file="$CACHE/$4.gguf"
  if [ ! -f "$file" ] || [ "$(sha256 "$file")" != "$4" ]; then
    local partial
    partial="$(mktemp "$CACHE/partial.XXXXXX")"
    curl -fsSL --retry 3 -o "$partial" "https://huggingface.co/$2/resolve/$3/ggml-model-Q5_K_M.gguf" \
      || { rm -f "$partial"; echo "error: $1 の重みを取得できません（$2）" >&2; exit 1; }
    if [ "$(sha256 "$partial")" != "$4" ]; then
      rm -f "$partial"
      echo "error: $1 の重みの SHA-256 が合いません（$2）" >&2
      exit 1
    fi
    mv "$partial" "$file"
  fi
  cp "$file" "$DEST/$1.gguf"
}

fetch zenz-xsmall Miwa-Keita/zenz-v3.1-xsmall-gguf 5c0c4db8c8cc66a6ef01520475bebd56b41f6236 \
  189638370c43292fd54ba5e83854b24887ddd57e8914e19095514e663f60c7f5
fetch zenz-small Miwa-Keita/zenz-v3.1-small-gguf ddf6e44b2e05ab7ea9a3e31559c5e7948761365c \
  4de930c06bef8c263aa1aa40684af206db4ce1b96375b3b8ed0ea508e0b14f6c
