#!/usr/bin/env python3
"""把合成夹具 SVG 与 JS 金标 PCM 内嵌成 MoonBit 模块。

读取 fixtures/synthetic/*.svg 与 fixtures/golden/*.f32，
输出 audio/codeaudio/decode/fixtures/fixtures.mbt。
"""

import base64
import os

NAMES = [
    ("a", "a-hop512-sparse"),
    ("b", "b-hop1024-dense"),
    ("c", "c-hop128-segments"),
]


def main() -> None:
    lines = ["// 由 tools/gen_synthetic_fixtures.py + tools/js_oracle.mjs 生成，请勿手改。\n"]
    for short, name in NAMES:
        with open(f"fixtures/synthetic/{name}.svg", encoding="utf-8") as handle:
            svg = handle.read().rstrip("\n")
        with open(f"fixtures/golden/{name}.f32", "rb") as handle:
            pcm = handle.read()
        encoded = base64.b64encode(pcm).decode("ascii")
        lines.append(f"///|\npub let fixture_{short}_svg : String =\n  #|{svg}\n")
        chunks = [encoded[i : i + 100] for i in range(0, len(encoded), 100)]
        literal = " +\n    ".join(f'"{chunk}"' for chunk in chunks)
        lines.append(f"///|\npub let fixture_{short}_pcm_b64 : String =\n    {literal}\n")
    os.makedirs("audio/codeaudio/decode/fixtures", exist_ok=True)
    with open("audio/codeaudio/decode/fixtures/fixtures.mbt", "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines))


if __name__ == "__main__":
    main()
