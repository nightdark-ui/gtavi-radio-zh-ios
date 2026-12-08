#!/usr/bin/env bash
# 下载并解出基础资源包（radio/music/npc，约 195 MB），放进 App 的 bundle 目录。
# 已存在则跳过（CI 上配合 actions/cache 用）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Resources/packs"
ZIP_URL="https://github.com/cuicui-V5/gtavi-radio-zh-android/releases/download/packs-v1.0.0/base_packs.zip"

mkdir -p "$DEST"

if [ -f "$DEST/radio/fp_index.bin" ] && [ -f "$DEST/npc/subtitles.sqlite" ]; then
  echo "[fetch_packs] packs already present, skip"
  du -sh "$DEST"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "[fetch_packs] downloading base_packs.zip (~141 MiB) ..."
curl -fL --retry 4 --retry-delay 3 --connect-timeout 20 -o "$TMP/base_packs.zip" "$ZIP_URL"
ls -lh "$TMP/base_packs.zip"

echo "[fetch_packs] extracting ..."
unzip -q "$TMP/base_packs.zip" -d "$TMP/x"

# 上游包的层级不完全确定（packs/、apk_assets/packs/ 或直接平铺），
# 用「找到 radio 目录 → 取它的父目录」来定位，避免硬编码。
RADIO_DIR="$(find "$TMP/x" -type d -name radio | head -n 1)"
if [ -z "$RADIO_DIR" ]; then
  echo "[fetch_packs] ERROR: cannot locate a 'radio' folder inside the zip" >&2
  echo "[fetch_packs] zip top-level layout:" >&2
  find "$TMP/x" -maxdepth 4 -type d | head -n 40 >&2
  exit 1
fi
SRC="$(dirname "$RADIO_DIR")"
echo "[fetch_packs] source root: $SRC"
ls -1 "$SRC" >&2

for id in radio music npc; do
  if [ ! -d "$SRC/$id" ]; then
    echo "[fetch_packs] ERROR: missing pack $id in $SRC" >&2
    exit 1
  fi
  rm -rf "$DEST/$id"
  cp -R "$SRC/$id" "$DEST/$id"
done

rm -f "$DEST/.gitkeep"
echo "[fetch_packs] done:"
du -sh "$DEST"/radio "$DEST"/music "$DEST"/npc
