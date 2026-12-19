#!/usr/bin/env bash
# 用官方示例的内嵌 JS 解码器做逐样本对拍。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${TMPDIR:-/tmp}/moon-sine-codeaudio"
mkdir -p "$OUT"

if [ ! -f fixtures/official/tea.svg ]; then
  bash tools/fetch_official_fixtures.sh
fi

for name in tea shinchan; do
  node tools/js_oracle.mjs \
    fixtures/official/tea.svg \
    "fixtures/official/$name.svg" \
    "$OUT/$name-gold.f32" \
    "$OUT/$name-gold.json"
  moon run cmd/main -- decode "fixtures/official/$name.svg" \
    -o "$OUT/$name-ours.f32" --format f32
  python3 tools/compare_f32.py "$OUT/$name-gold.f32" "$OUT/$name-ours.f32"
done
