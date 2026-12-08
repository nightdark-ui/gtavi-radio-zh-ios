#!/usr/bin/env bash
# 拉取 chiaki-ng 源码（P4 串流客户端的基础库）
set -euo pipefail

VERSION="${CHIAKI_VERSION:-main}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/vendor/chiaki-ng"

if [ -d "$DEST/lib" ]; then
  echo "chiaki-ng 已存在：$DEST"
  exit 0
fi

mkdir -p "$ROOT/vendor"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

URL="https://codeload.github.com/chiaki-ng/chiaki-ng/tar.gz/refs/heads/$VERSION"
echo "下载 $URL"
curl -fL --retry 4 --retry-delay 2 -o "$TMP/chiaki.tar.gz" "$URL"
tar -xzf "$TMP/chiaki.tar.gz" -C "$TMP"
SRC="$(find "$TMP" -maxdepth 1 -type d -name 'chiaki-ng-*' | head -1)"
[ -n "$SRC" ] || { echo "解压失败"; exit 1; }
mv "$SRC" "$DEST"
echo "chiaki-ng -> $DEST"
ls "$DEST/lib/src" | head -20
