#!/usr/bin/env bash
# L3 对拍：本仓编码器生成的 SVG 必须能被官方 JS 解码器播放，
# 且官方解码结果与本仓解码结果逐样本一致。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="${TMPDIR:-/tmp}/moon-sine-codeaudio-encode"
mkdir -p "$OUT"

if [ ! -f fixtures/official/tea.svg ]; then
  bash tools/fetch_official_fixtures.sh
fi

python3 - "$OUT/source.wav" <<'PY'
import math
import struct
import sys

path = sys.argv[1]
rate = 16000
frames = rate * 3
payload = bytearray()
for i in range(frames):
    value = int(round(0.5 * math.sin(2.0 * math.pi * 440.0 * i / rate) * 32767.0))
    payload += struct.pack("<h", value)
header = (
    b"RIFF"
    + struct.pack("<I", 36 + len(payload))
    + b"WAVEfmt "
    + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
    + b"data"
    + struct.pack("<I", len(payload))
)
open(path, "wb").write(header + payload)
PY

moon run cmd/main --target native -- encode "$OUT/source.wav" \
  -o "$OUT/encoded.svg" --force --json
node tools/js_oracle.mjs fixtures/official/tea.svg "$OUT/encoded.svg" \
  "$OUT/official.f32" "$OUT/official.json"
moon run cmd/main --target native -- decode "$OUT/encoded.svg" \
  --format f32 -o "$OUT/ours.f32" --force
python3 tools/compare_f32.py "$OUT/official.f32" "$OUT/ours.f32"

python3 - "$OUT/source.wav" "$OUT/official.f32" <<'PY'
import math
import struct
import sys

wav_path, f32_path = sys.argv[1], sys.argv[2]
raw = open(wav_path, "rb").read()
offset = raw.find(b"data")
length = struct.unpack("<I", raw[offset + 4 : offset + 8])[0]
reference = [v / 32768.0 for v in struct.unpack(f"<{length // 2}h", raw[offset + 8 : offset + 8 + length])]
decoded = struct.unpack(f"<{len(open(f32_path, 'rb').read()) // 4}f", open(f32_path, "rb").read())
signal = sum(v * v for v in reference)
noise = sum((a - b) ** 2 for a, b in zip(reference, decoded))
print(f"official decoder vs source: samples={len(decoded)} snr_db={10.0 * math.log10(signal / noise):.4f}")
PY
