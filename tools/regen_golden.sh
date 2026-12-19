#!/usr/bin/env bash
# 重新生成合成夹具与 JS 金标（需要 Node 与 fixtures/official/tea.svg）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

python3 tools/gen_synthetic_fixtures.py
for name in a-hop512-sparse b-hop1024-dense c-hop128-segments; do
  node tools/js_oracle.mjs fixtures/official/tea.svg \
    "fixtures/synthetic/$name.svg" \
    "fixtures/golden/$name.f32" \
    "fixtures/golden/$name.json"
done
echo "golden PCM regenerated; embedded copies live in audio/codeaudio/decode/fixtures.mbt"
python3 tools/embed_fixtures.py
