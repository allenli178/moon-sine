#!/usr/bin/env python3
"""逐样本比较两个 little-endian f32 PCM 文件。"""

import struct
import sys


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: compare_f32.py <expected.f32> <actual.f32> [tolerance]", file=sys.stderr)
        return 2
    expected_path, actual_path = sys.argv[1], sys.argv[2]
    tolerance = float(sys.argv[3]) if len(sys.argv) > 3 else 1.0e-6
    expected = open(expected_path, "rb").read()
    actual = open(actual_path, "rb").read()
    if len(expected) != len(actual):
        print(f"size mismatch: {len(expected)} vs {len(actual)}", file=sys.stderr)
        return 1
    count = len(expected) // 4
    left = struct.unpack(f"<{count}f", expected)
    right = struct.unpack(f"<{count}f", actual)
    maximum = 0.0
    total = 0.0
    differing = 0
    for a, b in zip(left, right):
        difference = abs(a - b)
        total += difference
        if difference > 0.0:
            differing += 1
        maximum = max(maximum, difference)
    print(
        f"{actual_path}: samples={count} max_abs={maximum:.12g} "
        f"mean_abs={total / count:.12g} differing={differing}"
    )
    return 0 if maximum <= tolerance else 1


if __name__ == "__main__":
    raise SystemExit(main())
