#!/usr/bin/env python3
"""生成 CodeAudio 合成夹具（schema 与官方 SVG 完全一致）。

用法：python3 tools/gen_synthetic_fixtures.py [out_dir]
默认输出到 fixtures/synthetic。
这些 SVG 不含 JS 解码器；金标 PCM 由 tools/js_oracle.mjs 用官方示例中的
解码器生成。
"""

import math
import os
import sys

RATES = {}


def edge_bins(rate, hop):
    hz = [0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, rate // 2]
    return [max(0, min(hop, math.ceil(f * 2 * hop / rate - 0.5))) for f in hz]


def stamp(frame, rate, hop):
    if frame == 0:
        return "0s"
    value = frame * hop / rate
    text = f"{value:.7f}".rstrip("0").rstrip(".")
    return f"{text}s"


def bins_text(runs):
    return " ".join(f"{start}:{','.join(str(v) for v in values)}" for start, values in runs)


def band_block(rate, hop, frames, seed):
    edges = edge_bins(rate, hop)
    lines = []
    for index in range(11):
        if frames <= 6:
            knots = [(0, -70 - index * 3), (frames - 1, -55 - index * 2)]
        else:
            mid = frames // 2
            knots = [
                (0, -72 - index * 2),
                (mid, -58 - (index * 3 + seed) % 17),
                (frames - 1, -66 - index),
            ]
        text = " ".join(f"{stamp(frame, rate, hop)}:{db}" for frame, db in knots)
        lines.append(
            f'<band lo="{edges[index]}" hi="{edges[index + 1]}" knots="{text}"/>'
        )
    return "".join(lines)


def make_svg(profile, rate, hop, samples, noise_gain, peak, segments):
    frames = math.ceil(samples / hop) + 1
    duration = f"{samples / rate:.7f}".rstrip("0").rstrip(".")
    body = []
    for start, gain_db, rows in segments:
        body.append(f'<g at="{stamp(start, rate, hop)}" gainDb="{gain_db}">')
        for frame, offset, runs in rows:
            body.append(
                f'<cosine at="{stamp(frame, rate, hop)}" gainOffsetDb="{offset}" '
                f'bins="{bins_text(runs)}"/>'
            )
        body.append("</g>")
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64">'
        f'<audio xmlns="urn:audio-mdct" profile="{profile}" rate="{rate}" '
        f'samples="{samples}" duration="{duration}s" noiseGain="{noise_gain}" '
        f'peak="{peak}">'
        '<g id="mdct-main">'
        + "".join(body)
        + "</g>"
        + '<g id="stochastic-background">'
        + band_block(rate, hop, frames, 3)
        + "</g></audio></svg>\n"
    )


def fixture_a():
    rate, hop, samples = 16000, 512, 4096
    segments = []
    rows = []
    for frame in range(8):
        base = 18 + (frame % 3)
        runs = [
            (base, [7 - frame % 3, -6 + frame % 2]),
            (base + 19, [-6, 5]),
            (base + 39, [4, -5, 3]),
            (base + 58, [-4]),
        ]
        rows.append((frame, (frame % 5) - 2, runs))
    segments.append((0, -18, rows))
    return make_svg(
        "mdct-r16000-h512-q9-legacybg", rate, hop, samples, "0.5", "0.99", segments
    )


def fixture_b():
    rate, hop, samples = 16000, 1024, 4096
    segments = []
    rows = []
    for frame in range(5):
        runs = []
        for start in [0, 16, 32, 48, 64, 80, 96, 112, 992]:
            values = [((frame + start + i) % 19) - 9 for i in range(16)]
            runs.append((start, values))
        rows.append((frame, (frame % 7) - 3, runs))
    segments.append((0, -22, rows))
    return make_svg(
        "mdct-r16000-h1024-q9-legacybg", rate, hop, samples, "0.5", "0.99", segments
    )


def fixture_c():
    rate, hop, samples = 16000, 128, 4096
    segments = []
    for seg_index, start in enumerate([0, 16, 32]):
        rows = []
        for frame in range(start, min(start + 16, 33)):
            runs = [
                (0, [1, -2, 3, -4, 0, 5, 0, 6]),
                (8, [-7, 8, -9, 9]),
                (13, [-9, 0, 9]),
                (28, [2, -2, 2, -2]),
                (32, [3, 0, -3, 0, 3, 0, -3, 0]),
                (99, [-1, 1, -1, 1]),
            ]
            rows.append((frame, (frame % 9) - 4, runs))
        segments.append((start, -20 - seg_index * 2, rows))
    return make_svg(
        "mdct-r16000-h128-q9-legacybg", rate, hop, samples, "0.8", "0", segments
    )


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "fixtures/synthetic"
    os.makedirs(out_dir, exist_ok=True)
    fixtures = {
        "a-hop512-sparse.svg": fixture_a(),
        "b-hop1024-dense.svg": fixture_b(),
        "c-hop128-segments.svg": fixture_c(),
    }
    for name, content in fixtures.items():
        path = os.path.join(out_dir, name)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(content)
        print(f"wrote {path} ({len(content)} bytes)")


if __name__ == "__main__":
    main()
