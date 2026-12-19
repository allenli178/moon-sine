#!/usr/bin/env bash
# 拉取官方 Qwen-SVG 示例（含内嵌 JS 解码器）。文件较大且非本仓库资产，
# 只放在 gitignore 的 fixtures/official/ 下，不提交。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/fixtures/official"
mkdir -p "$OUT"

TEA_URL="https://ofasys-vgen-shanghai.oss-cn-shanghai.aliyuncs.com/qwen-svg/blog/f135dd4-20261208T200926Z/assets/01doreameng.svg?OSSAccessKeyId=LTAI5t8TikiJXmb33ncSnHJz&Expires=1828296566&Signature=d5SljOvfBzN6by9ySs77MP4iNKM%3D"
SHIN_URL="https://ofasys-vgen-shanghai.oss-cn-shanghai.aliyuncs.com/qwen-svg/tmp/shinchan-20261210T080258Z/%E8%9C%A1%E7%AC%94%E5%B0%8F%E6%96%B0.svg?OSSAccessKeyId=LTAI5t9A9sgMbfwc31wizxYZ&Expires=1828425778&Signature=HG9Ke4drNmB0MXMUgFrHx368WFI%3D"

curl -fsSL --retry 3 -o "$OUT/tea.svg" "$TEA_URL"
curl -fsSL --retry 3 -o "$OUT/shinchan.svg" "$SHIN_URL"
echo "downloaded official fixtures to $OUT"
