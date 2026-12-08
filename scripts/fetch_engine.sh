#!/usr/bin/env bash
# 从上游 Android 仓库拉取 C++20 识别内核（与 Android 版同源，只多一个 C 语言 façade）。
# 版本固定在 tag v1.1.1，格式与字幕库完全一致。
set -euo pipefail

REPO="cuicui-V5/gtavi-radio-zh-android"
REF="${GAMESUB_ENGINE_REF:-v1.1.1}"
BASE="https://raw.githubusercontent.com/${REPO}/${REF}/app/src/main/cpp"
OUT="$(cd "$(dirname "$0")/.." && pwd)/engine/vendor"

FILES=(
  audfprint_extractor.cpp audfprint_extractor.hpp
  conversation_engine.cpp conversation_engine.hpp
  fp_index.cpp fp_index.hpp
  mic_array_dsp.cpp mic_array_dsp.hpp
  police_matcher.cpp police_matcher.hpp
  recognition_session.cpp recognition_session.hpp
  spectral_denoiser.cpp spectral_denoiser.hpp
  tracker.cpp tracker.hpp
  resampler.hpp ring_buffer.hpp
)

mkdir -p "$OUT"

if [ "${1:-}" != "--force" ] && [ -f "$OUT/recognition_session.cpp" ] && [ -f "$OUT/police_matcher.hpp" ]; then
  echo "[fetch_engine] already present in $OUT (use --force to refresh)"
  exit 0
fi

for f in "${FILES[@]}"; do
  echo "[fetch_engine] $f"
  curl -fsSL --retry 4 --retry-delay 2 --connect-timeout 20 "$BASE/$f" -o "$OUT/$f"
  size=$(wc -c < "$OUT/$f" | tr -d ' ')
  if [ "$size" -lt 500 ]; then
    echo "[fetch_engine] ERROR: $f looks truncated ($size bytes)" >&2
    exit 1
  fi
  # 校验确实是 headless 内核源码，而不是 GitHub 的错误页
  if ! grep -q "gamesub" "$OUT/$f" && ! grep -q "pragma once" "$OUT/$f"; then
    echo "[fetch_engine] ERROR: $f does not look like engine source" >&2
    exit 1
  fi
done

echo "[fetch_engine] done: $(ls -1 "$OUT" | wc -l | tr -d ' ') files -> $OUT"
