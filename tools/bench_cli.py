#!/usr/bin/env python3
"""CodeAudio CLI / 端到端压测。

测量方式：
- 每个场景用 fork + execv 启动一个独立进程，父进程用 wait4 取
  ru_maxrss（KiB，Linux 上的峰值 RSS）与用户/系统 CPU 时间；
- 墙钟用 time.monotonic 包住 fork..wait4，包含进程启动与文件读写；
- chunked 场景（格式上限 samples <= 1_440_000，5 分钟按 60s 分片）
  把每个分片的墙钟相加，吞吐按总样本数计算；
- 中位数取 reps 次；峰值 RSS 取 reps 次最大值。

库级 / 阶段级基准由 `moon bench` 负责，本脚本只负责 CLI 端到端与内存。

用法：
  python3 tools/bench_cli.py --fixtures /tmp/moon-sine-bench
  python3 tools/bench_cli.py --fixtures /tmp/moon-sine-bench --out /tmp/bench.json
  python3 tools/bench_cli.py --fixtures /tmp/moon-sine-bench --js-oracle fixtures/official/tea.svg
"""

from __future__ import annotations

import argparse
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MIB = 1024.0 * 1024.0
REPO = Path(__file__).resolve().parent.parent
CLI = REPO / "_build/native/release/build/cmd/main/main.exe"
GEN = REPO / "_build/native/release/build/bench/main/main.exe"
MANIFEST = "manifest.json"


def ensure_fixtures(fixtures: Path) -> None:
    if (fixtures / MANIFEST).exists():
        return
    print(f"fixtures missing, generating into {fixtures} ...", file=sys.stderr)
    subprocess.run(
        [str(GEN), "gen", str(fixtures)],
        check=True,
        cwd=REPO,
    )


def run_measured(argv: list[str], log_path: Path) -> dict:
    """fork/exec 一个子进程，返回墙钟、CPU 时间与峰值 RSS。"""
    with open(log_path, "wb") as log:
        start = time.monotonic()
        pid = os.fork()
        if pid == 0:  # child
            try:
                os.dup2(log.fileno(), 1)
                os.dup2(log.fileno(), 2)
                os.execvpe(argv[0], argv, os.environ)
            except BaseException:
                os._exit(127)
        _, status, usage = os.wait4(pid, 0)
        wall = time.monotonic() - start
    code = os.waitstatus_to_exitcode(status)
    return {
        "code": code,
        "wall_s": wall,
        "cpu_user_s": usage.ru_utime,
        "cpu_sys_s": usage.ru_stime,
        "maxrss_kib": usage.ru_maxrss,
    }


def summarize(runs: list[dict]) -> dict:
    walls = [run["wall_s"] for run in runs]
    return {
        "wall_s": statistics.median(walls),
        "wall_min_s": min(walls),
        "wall_max_s": max(walls),
        "cpu_s": statistics.median(
            [run["cpu_user_s"] + run["cpu_sys_s"] for run in runs]
        ),
        "maxrss_mib": max(run["maxrss_kib"] for run in runs) / 1024.0,
        "reps": len(runs),
    }


def repeats_for(duration: int) -> int:
    if duration >= 300:
        return 1
    if duration >= 60:
        return 2
    return 3


def measure_entry(
    entry: dict, fixtures: Path, workdir: Path
) -> tuple[dict, list[str]]:
    errors: list[str] = []
    duration = int(entry["duration_s"])
    reps = repeats_for(duration)
    samples = float(entry.get("samples", entry.get("frames", 0)))
    rate = float(entry["rate"])
    kind = entry["kind"]
    files = entry["files"]
    if kind == "probe":
        # probe 只解析元数据，取首片即可。
        samples = samples / len(files)
        files = files[:1]
    runs: list[dict] = []
    for rep in range(reps):
        out_file = workdir / f"rep{rep}"
        chunk_runs: list[dict] = []
        for index, rel in enumerate(files):
            src = fixtures / rel
            out = None
            if kind == "decode":
                out = out_file.with_suffix(f".{index}.wav")
                argv = [
                    str(CLI),
                    "decode",
                    str(src),
                    "-o",
                    str(out),
                    "--force",
                    "--json",
                ]
            elif kind == "probe":
                argv = [str(CLI), "probe", str(src), "--json"]
            else:
                out = out_file.with_suffix(f".{index}.svg")
                argv = [
                    str(CLI),
                    "encode",
                    str(src),
                    "-o",
                    str(out),
                    "--force",
                    "--json",
                    "--rate",
                    str(entry["target_rate"]),
                ]
            log = workdir / f"rep{rep}-{index}.log"
            result = run_measured(argv, log)
            if result["code"] != 0:
                errors.append(
                    f"{entry['id']} chunk {index} exited {result['code']}: "
                    f"{log.read_text(errors='replace')[:400]}"
                )
            result["output_bytes"] = (
                out.stat().st_size if out is not None and out.exists() else 0
            )
            chunk_runs.append(result)
        combined = {
            "code": max(run["code"] for run in chunk_runs),
            "wall_s": sum(run["wall_s"] for run in chunk_runs),
            "cpu_user_s": sum(run["cpu_user_s"] for run in chunk_runs),
            "cpu_sys_s": sum(run["cpu_sys_s"] for run in chunk_runs),
            "maxrss_kib": max(run["maxrss_kib"] for run in chunk_runs),
            "output_bytes": sum(run["output_bytes"] for run in chunk_runs),
        }
        runs.append(combined)
    summary = summarize(runs)
    audio_seconds = samples / rate
    summary.update(
        {
            "id": entry["id"],
            "kind": kind,
            "waveform": entry["waveform"],
            "duration_s": duration,
            "samples": samples,
            "rate": rate,
            "chunks": len(files),
            "channels": entry.get("channels", 1),
            "hop": entry.get("hop", 0),
            "dense": entry.get("dense", False),
            "output_bytes": runs[0]["output_bytes"],
            "samples_per_s": samples / summary["wall_s"],
            "realtime_x": audio_seconds / summary["wall_s"],
        }
    )
    return summary, errors


def parse_bench_log(text: str) -> list[dict]:
    """解析 `moon bench` 的表格行：name time ± σ range ..."""
    rows: list[dict] = []
    units = {"ns": 1e-9, "us": 1e-6, "µs": 1e-6, "ms": 1e-3, "s": 1.0}
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 3 or parts[1] in {"time", "name"}:
            continue
        unit = parts[2]
        if unit not in units:
            continue
        try:
            value = float(parts[1]) * units[unit]
        except ValueError:
            continue
        rows.append({"name": parts[0], "seconds": value, "unit": unit})
    return rows


def run_moon_bench(package: str, target: str, label: str) -> list[dict]:
    argv = [
        "moon",
        "bench",
        "--release",
        "--target",
        target,
        package,
    ]
    result = subprocess.run(argv, cwd=REPO, capture_output=True, text=True)
    log = Path(f"/tmp/bench-{label}-{target}.txt")
    log.write_text(result.stdout + result.stderr)
    if result.returncode != 0:
        print(f"warning: {argv} exited {result.returncode}", file=sys.stderr)
    return parse_bench_log(result.stdout)


def run_js_oracle(
    decoder: Path, fixtures: Path, entries: list[dict], workdir: Path
) -> list[dict]:
    rows: list[dict] = []
    for entry in entries:
        if entry["kind"] != "decode" or int(entry["duration_s"]) not in (1, 10, 60):
            continue
        if entry.get("hop") != 512 or entry["waveform"] not in ("dense", "tone", "noise"):
            continue
        src = fixtures / entry["files"][0]
        if src.stat().st_size > 2_000_000:
            print(
                f"skip JS oracle on {entry['id']}: official decoder caps input at 2 MB",
                file=sys.stderr,
            )
            continue
        out = workdir / "oracle.f32"
        log = workdir / "oracle.log"
        result = run_measured(
            ["node", str(REPO / "tools/js_oracle.mjs"), str(decoder), str(src), str(out)],
            log,
        )
        if result["code"] != 0:
            print(f"warning: JS oracle failed on {entry['id']}", file=sys.stderr)
            continue
        samples = float(entry["samples"])
        rows.append(
            {
                "id": entry["id"],
                "samples": samples,
                "wall_s": result["wall_s"],
                "maxrss_mib": result["maxrss_kib"] / 1024.0,
                "samples_per_s": samples / result["wall_s"],
                "realtime_x": samples / float(entry["rate"]) / result["wall_s"],
            }
        )
    return rows


def markdown_cli(rows: list[dict]) -> str:
    lines = [
        "| 场景 | 类型 | 时长 | 墙钟 (s) | 峰值 RSS (MiB) | 样本/秒 | 实时倍率 |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for row in sorted(rows, key=lambda r: (r["kind"], r["duration_s"], r["id"])):
        lines.append(
            "| {id} | {kind} | {duration_s}s | {wall_s:.3f} | {maxrss_mib:.1f} | "
            "{samples_per_s:.0f} | {realtime_x:.1f}× |".format(**row)
        )
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixtures", default="/tmp/moon-sine-bench")
    parser.add_argument("--out", default="/tmp/moon-sine-bench/results.json")
    parser.add_argument("--only", default="", help="只跑 id 包含此子串的场景")
    parser.add_argument("--kinds", default="decode,probe,encode")
    parser.add_argument("--skip-library", action="store_true")
    parser.add_argument("--targets", default="native,wasm,js")
    parser.add_argument("--js-oracle", default="")
    parser.add_argument("--oracle-only", action="store_true", help="只跑 JS 解码器参照")
    parser.add_argument("--build", action="store_true", help="先构建 CLI 与夹具生成器")
    args = parser.parse_args()

    fixtures = Path(args.fixtures)
    if args.build:
        subprocess.run(
            ["moon", "build", "--release", "--target", "native", "cmd/main", "bench/main"],
            cwd=REPO,
            check=True,
        )
    ensure_fixtures(fixtures)

    entries = json.loads((fixtures / MANIFEST).read_text())["entries"]
    kinds = set(args.kinds.split(","))
    selected = [
        entry
        for entry in entries
        if entry["kind"] in kinds and (not args.only or args.only in entry["id"])
    ]
    if "probe" in kinds:
        # probe 只解析元数据：每个解码场景只跑首片，避免重复计数。
        for entry in entries:
            if entry["kind"] != "decode":
                continue
            if args.only and args.only not in entry["id"]:
                continue
            if int(entry["duration_s"]) > 60:
                continue
            selected.append({**entry, "kind": "probe", "id": "probe-" + entry["id"]})

    tempdir = Path(tempfile.mkdtemp(prefix="codeaudio-bench-"))
    cli_rows: list[dict] = []
    errors: list[str] = []
    for entry in ([] if args.oracle_only else selected):
        scenario = dict(entry)
        summary, problems = measure_entry(scenario, fixtures, tempdir)
        cli_rows.append(summary)
        errors.extend(problems)
        print(
            f"{summary['id']}: {summary['wall_s']:.3f}s, "
            f"{summary['maxrss_mib']:.1f} MiB, {summary['realtime_x']:.1f}x",
            file=sys.stderr,
        )

    library: dict[str, list[dict]] = {}
    if not args.skip_library:
        for target in args.targets.split(","):
            for package in ("bench/throughput", "audio/codeaudio/decode", "audio/codeaudio/encode"):
                library.setdefault(package, []).extend(
                    run_moon_bench(package, target, package.replace("/", "-"))
                )

    oracle: list[dict] = []
    if args.js_oracle:
        oracle = run_js_oracle(Path(args.js_oracle), fixtures, entries, tempdir)

    report = {
        "cli": cli_rows,
        "library": library,
        "js_oracle": oracle,
        "errors": errors,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, indent=2))

    print(markdown_cli(cli_rows))
    if oracle:
        print("\n| JS oracle 场景 | 墙钟 (s) | 样本/秒 | 实时倍率 |")
        print("|---|---:|---:|---:|")
        for row in oracle:
            print(
                f"| {row['id']} | {row['wall_s']:.3f} | "
                f"{row['samples_per_s']:.0f} | {row['realtime_x']:.1f}× |"
            )
    if errors:
        print("\nERRORS:", file=sys.stderr)
        for error in errors:
            print(error, file=sys.stderr)
    print(f"\nJSON: {out}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
