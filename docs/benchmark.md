# CodeAudio 性能与内存基线

本文件记录 `feat/codeaudio`（M2 完成点 `f6afde4`）的压测环境、方法、
数字与优化建议。基线代码不修改数值路径；所有数字均可由仓库内脚本重建。

## 1. 环境与测量方法

### 1.1 硬件与工具链

| 项 | 值 |
|---|---|
| CPU | AMD EPYC 9Y24（5 vCPU，2.6 GHz，共享虚拟机，无绑核） |
| 内存 | 10 GiB（MemTotal 10,312,256 KiB，压测时可用约 9 GiB） |
| OS | Debian GNU/Linux 13（trixie），Linux 6.18.5 |
| MoonBit | moon 0.1.20261207 (454d7df 2026-12-07)，moonc 1.0.0-rc2 |
| Node | v22.23.4（js 目标与官方 JS 解码器参照） |
| Python | 3.13.5（仅标准库，用于 CLI 进程测量） |

### 1.2 构建与测量口径

```bash
export PATH=$HOME/.moon/bin:$PATH
moon build --release --target native cmd/main bench/main
```

- **库级吞吐**：`moon bench --release --target <native|wasm|js>`。使用
  `moonbitlang/core/bench` 的单调时钟，自动批量到约 100 ms 后取 10 个
  样本的中位数；表中给的是 `moon bench` 的 mean。
- **阶段耗时**：`audio/codeaudio/{decode,encode}/*_bench.mbt` 为白盒基准，
  直接调用私有热点函数（反量化帧、IMDCT/OLA 帧、分析 MDCT 帧、量化帧、
  metadata 序列化）。逐帧成本 × 帧数即可与整条流水线交叉核对。
- **端到端 CLI**：`tools/bench_cli.py` 对每个场景 `fork + execv` 一个独立
  进程，父进程用 `wait4` 读取 `ru_maxrss`（KiB）与用户/系统 CPU 时间；
  墙钟包含进程启动、文件读写与 CLI 自检。重复次数：1 s/10 s 场景 3 次，
  60 s 场景 2 次，300 s 场景 1 次（本身已是 5 个分片）；取中位墙钟、
  峰值 RSS 取各次最大值。
- **wasm** 由 `moonrun` 执行 MoonBit wasm 产物；**js** 目标在 Node 22 下
  运行，对应“Node 中的库级 benchmark”。
- **官方 JS 解码器参照**：`tools/js_oracle.mjs` 用 `fixtures/official/tea.svg`
  内嵌的官方解码函数，在同一台机器上测同一批 SVG。

### 1.3 夹具与格式上限

格式硬约束：`samples <= 1_440_000`（16 kHz 下 90 s）。因此 5 分钟场景
按 **5 × 60 s 分片** 处理，CLI 墙钟与样本数按分片求和；每片的峰值 RSS
代表该进程的内存上限。

```bash
./_build/native/release/build/bench/main/main.exe gen /tmp/moon-sine-bench
```

生成 733 MiB、耗时约 66 s，内容包括：

| 类别 | 覆盖 |
|---|---|
| WAV 输入 | 静音 / 440 Hz 单音 / 20 Hz–0.45·fs 扫频 / 白噪声 / 满幅方波；16 kHz 单声道，44.1 kHz 与 48 kHz 立体声；1 / 10 / 60 / 300 s |
| 编码 SVG | 上述 WAV 经本仓编码器（hop 512、预算 96 系数）产出，用于真实稀疏解码 |
| 解码最坏 SVG | hop 512 且每帧 512 个非零系数（q9 全量）；另有 hop 128 / 1024 / 1536 的 10 s 版本 |
| manifest | `manifest.json` 列出场景、分片、样本数、码率与通道数 |

夹具全部生成在临时目录，不提交仓库；`.gitignore` 已排除
`fixtures/official/` 与 `fixtures/golden/`。

## 2. 解码吞吐

### 2.1 库级（公开 API，无进程启动与文件 IO）

| 场景 | native | wasm (moonrun) | js (Node) |
|---|---:|---:|---:|
| dense hop512 1 s（16k 样本） | 17.52 ms / 57.1× | 36.63 ms / 27.3× | 31.57 ms / 31.7× |
| dense hop512 10 s | 157.73 ms / 63.4× | 324.21 ms / 30.8× | 359.66 ms / 27.8× |
| dense hop512 60 s | 947.14 ms / 63.3× | 1790 ms / 33.5× | 2380 ms / 25.2× |
| sparse 单音 1 s | 16.14 ms / 62.0× | 31.43 ms / 31.8× | 29.29 ms / 34.1× |
| sparse 单音 10 s | 50.92 ms / 196.4× | 97.04 ms / 103.1× | 114.49 ms / 87.3× |
| sparse 单音 60 s | 257.59 ms / 232.9× | 474.62 ms / 126.4× | 579.89 ms / 103.5× |
| dense hop128 10 s | 52.26 ms / 191.4× | 107.36 ms / 93.1× | 137.80 ms / 72.6× |
| dense hop1536 10 s（流式） | 844.37 ms / 11.8× | 1060 ms / 9.4× | 1000 ms / 10.0× |
| probe（只解析元数据）10 s | 13.07 ms | 37.56 ms | 75.25 ms |
| 其中纯 XML 扫描 10 s | 1.62 ms | 3.85 ms | 7.84 ms |

“实时倍率”= 音频秒数 / 墙钟秒数，16 kHz 单声道。稀疏夹具是单音编码结果
（每帧 ≤96 个非零系数）；dense 是每帧 512 个非零系数的绝对最坏情况。

dense hop1024 的 native 数字取自 CLI（见 3.1），库级未单独跑；hop1536
走流式 OLA（hop > 1024），不复用余弦矩阵。

### 2.2 关键观察

- 解码速度由 **非零系数密度** 决定：dense 约 61–63×，单音稀疏约 200×，
  静音（全部振幅为 0，OLA 直接跳过）可达 1900×。
- `hop=1536` 是吞吐最坏路径：除 hop 变大带来的 3 倍乘加外，流式 OLA
  每帧重新生成余弦窗，单次乘加成本约为矩阵路径的 2.3 倍，最终只有 11.8×。
- js/wasm 在 60 s dense 上相对 native 慢 2.5×/1.9×；元数据解析慢得更多
  （js 的 probe 是 native 的 5.8 倍），字符串与分配开销在托管后端被放大。

## 3. 端到端 CLI（native release）

### 3.1 解码 / probe

| 场景 | 墙钟 | 峰值 RSS | 实时倍率 |
|---|---:|---:|---:|
| dense h512 1 s | 0.027 s | 10.9 MiB | 36.8× |
| dense h512 10 s | 0.187 s | 12.3 MiB | 53.4× |
| dense h512 60 s | 0.978 s | 42.9 MiB | 61.4× |
| dense h512 300 s（5×60 s） | 4.920 s | 43.0 MiB | 61.0× |
| dense h128 10 s | 0.063 s | 10.9 MiB | 158.0× |
| dense h1024 10 s | 0.335 s | 28.5 MiB | 29.9× |
| dense h1536 10 s | 0.871 s | 10.9 MiB | 11.5× |
| sparse 单音 1 / 10 / 60 / 300 s | 0.029 / 0.063 / 0.299 / 1.456 s | 10.9 / 10.9 / 23.5 / 23.7 MiB | 34.9 / 159.3 / 200.5 / 206.1× |
| sparse 白噪声 1 / 10 / 60 / 300 s | 0.024 / 0.154 / 0.869 / 4.388 s | 10.9 / 10.9 / 24.7 / 24.6 MiB | 41.4 / 65.1 / 69.0 / 68.4× |
| sparse 方波 1 / 10 / 60 / 300 s | 0.029 / 0.159 / 0.899 / 4.510 s | 10.9 / 10.9 / 24.7 / 24.9 MiB | 34.9 / 62.8 / 66.8 / 66.5× |
| sparse 扫频 1 / 10 / 60 / 300 s | 0.026 / 0.076 / 0.351 / 1.749 s | 10.9 / 10.9 / 23.1 / 23.1 MiB | 38.1 / 132.4 / 171.1 / 171.5× |
| sparse 静音 1 / 10 / 60 / 300 s | 0.010 / 0.014 / 0.031 / 0.159 s | 10.8 / 10.8 / 21.3 / 21.4 MiB | 99.5 / 719.1 / 1906.8 / 1888.6× |
| probe dense h512 1 / 10 / 60 s | 0.009 / 0.022 / 0.096 s | 10.9 / 10.9 / 29.8 MiB | — |

1 s 场景约 6–10 ms 是进程启动与动态加载的固定成本；60 s 以上可忽略。
WAV 写出本身极快（10 s 单声道 i16 约 0.86 ms，合 60 s 约 5 ms，占
端到端 <0.6%）。

### 3.2 编码（WAV → SVG，16 kHz，hop 512）

| 输入 | 1 s | 10 s | 60 s | 300 s（5×60 s） |
|---|---:|---:|---:|---:|
| 16 kHz 单声道 单音 | 0.060 s / 16.6× / 10.9 MiB | 0.363 s / 27.6× | 2.044 s / 29.4× / 29.1 MiB | 10.211 s / 29.4× / 29.0 MiB |
| 16 kHz 单声道 白噪声 | 0.058 s / 17.3× | 0.468 s / 21.4× | 2.755 s / 21.8× / 34.5 MiB | 13.765 s / 21.8× / 33.1 MiB |
| 16 kHz 单声道 方波 | 0.062 s / 16.0× | 0.473 s / 21.2× | 2.787 s / 21.5× / 34.0 MiB | 13.879 s / 21.6× / 34.3 MiB |
| 16 kHz 单声道 扫频 | 0.056 s / 17.7× | 0.370 s / 27.0× | 2.097 s / 28.6× / 29.2 MiB | 10.502 s / 28.6× / 28.3 MiB |
| 16 kHz 单声道 静音 | 0.042 s / 23.8× | 0.300 s / 33.3× | 1.738 s / 34.5× / 34.0 MiB | 8.718 s / 34.4× / 34.5 MiB |
| 44.1 kHz 立体声 单音 | 0.064 s / 15.7× | 0.374 s / 26.7× | 2.158 s / 27.8× / 76.2 MiB | 10.715 s / 28.0× / 76.1 MiB |
| 48 kHz 立体声 单音 | 0.058 s / 17.1× | 0.377 s / 26.5× | 2.143 s / 28.0× / 79.0 MiB | 10.748 s / 27.9× / 79.0 MiB |
| 44.1 kHz 立体声 白噪声 | 0.063 s / 16.0× | 0.491 s / 20.4× | 2.846 s / 21.1× / 76.0 MiB | 14.226 s / 21.1× / 76.1 MiB |
| 48 kHz 立体声 白噪声 | 0.059 s / 16.9× | 0.485 s / 20.6× | 2.834 s / 21.2× / 79.1 MiB | 14.250 s / 21.1× / 79.1 MiB |
| 44.1 kHz 立体声 方波 | 0.060 s / 16.6× | 0.479 s / 20.9× | 2.785 s / 21.5× / 76.0 MiB | 14.068 s / 21.3× / 76.0 MiB |
| 48 kHz 立体声 方波 | 0.061 s / 16.5× | 0.473 s / 21.1× | 2.808 s / 21.4× / 79.0 MiB | 13.994 s / 21.4× / 78.7 MiB |

说明：

- “输入”是 WAV 原始码率；编码目标固定 16 kHz 单声道（CLI 会先重采样）。
  立体声的“实时倍率”按输入音频时长计算。
- CLI `encode` 在写文件前会 **重新解码生成的 SVG 做自检**
  （[main_native.mbt](../cmd/main/main_native.mbt)）。因此 CLI 编码时间
  = 重采样 + 编码 + 一次完整解码 + IO；纯编码库级耗时见 4.2。
- 峰值 RSS 的主要来源：解码后的 PCM、`mono_samples` 的 f64 副本、
  编码的 `signal` 与整段 `spectra`。立体声 60 s 输入峰值 76–79 MiB，
  是本次压测的内存最坏情况。

### 3.3 与官方 JS 解码器同场景对比

官方解码函数来自 `fixtures/official/tea.svg`，输入为同一批夹具；
Node 进程启动（约 0.1 s）计入墙钟，因此 1 s 场景偏慢。

| 场景 | 本仓 CLI | 官方 JS | 比值 |
|---|---:|---:|---:|
| dense h512 1 s | 0.027 s | 0.157 s | 5.8× |
| dense h512 10 s | 0.187 s | 0.393 s | 2.1× |
| sparse 单音 1 s | 0.029 s | 0.155 s | 5.3× |
| sparse 单音 10 s | 0.063 s | 0.223 s | 3.5× |
| sparse 单音 60 s | 0.299 s | 0.518 s | 1.7× |
| sparse 白噪声 60 s | 0.869 s | 1.256 s | 1.4× |

官方解码器对输入有 **2 MB 上限**（`source.length > 2_000_000` 直接拒绝），
dense 60 s 的 SVG 约 2.1 MB，无法对比；官方示例本身也远未达到这种密度。
在同一 hop/密度下，本仓 native 解码约为官方 JS 的 1.4–2.1 倍速（扣除
Node 启动后）。

## 4. 阶段耗时占比（native）

### 4.1 解码：dense hop512 60 s（总计 947 ms）

| 阶段 | 单次成本 | 折算 60 s | 占比 |
|---|---:|---:|---:|
| XML 扫描 | 1.62 ms / 10 s | 9.7 ms | 1.0% |
| IR 解析与校验（probe − XML） | 11.45 ms / 10 s | 68.7 ms | 7.3% |
| 反量化 + legacybg 噪声 | 1.72 µs / 帧 | 3.2 ms | 0.3% |
| IMDCT + OLA | 449.19 µs / 帧 | 842.7 ms | 89.0% |
| 余弦矩阵构建、限幅扫描、f32 拷贝 | — | 22.8 ms | 2.4% |
| WAV 写出（CLI，另计） | 0.86 ms / 10 s | 5.2 ms | 0.5% |

拆解与整条流水线自洽（842.7 + 68.7 + 9.7 + 3.2 + 22.8 ≈ 947 ms）。

wasm / js 的同一拆解（单帧成本）：

| 阶段 | native | wasm | js |
|---|---:|---:|---:|
| 反量化一帧 | 1.72 µs | 3.94 µs (2.3×) | 2.88 µs (1.7×) |
| IMDCT/OLA 一帧 | 449.19 µs | 873.31 µs (1.9×) | 933.16 µs (2.1×) |
| XML 扫描 10 s | 1.62 ms | 3.85 ms (2.4×) | 7.84 ms (4.8×) |
| probe 10 s | 13.07 ms | 37.56 ms (2.9×) | 75.25 ms (5.8×) |

托管后端上 IMDCT 仍是主体（约 85–90%），但元数据解析占比从 8% 升到
10–19%，js 的整体 60 s 解码还额外受 GC 影响（2.38 s，比 10 s 线性外推
略慢）。

### 4.2 编码：单音 16 kHz 单声道 60 s（总计 1.75 s）

| 阶段 | 单次成本 | 折算 60 s | 占比 |
|---|---:|---:|---:|
| 分析 MDCT（含 2/N 缩放） | 874.61 µs / 帧 | 1640.8 ms | 93.8% |
| q9 量化 + run 选择 + RMS | 46.90 µs / 帧 | 88.0 ms | 5.0% |
| metadata 序列化 | 1.13 ms / 188 帧 | 11.3 ms | 0.6% |
| 单声道化与帧缓冲准备 | — | 约 10 ms | 0.6% |

立体声输入另加重采样：44.1/48 kHz 立体声 60 s 约 72 ms（10 s 为
12.08 / 11.44 ms），占编码总时间约 4%。wasm 的 MDCT 单帧 977.54 µs
（1.12×），量化 55.48 µs（1.18×）；js 的 MDCT 1.17 ms（1.34×）。
编码侧 wasm/js 与 native 的差距明显小于解码侧。

白噪声/方波的编码比单音慢约 8%（10 s：315.65 / 312.68 ms 对
292.64 ms），主要来自量化阶段候选 bin 更多、`select_runs` 排序更长。

## 5. 与设计基线（10.3）的核对

| 指标 | 设计阈值 | 实测 | 结论 |
|---|---|---|---|
| 解码 4.4 s dense，native | ≤ 300 ms | 约 70 ms（60 s = 947 ms 线性折算） | 通过 |
| 解码 4.4 s dense，wasm | ≤ 1.5 s | 约 131 ms | 通过 |
| 编码 4.4 s（含重采样），native | ≤ 800 ms | 约 128 ms | 通过 |
| 编码 4.4 s，wasm | ≤ 3 s | 约 147 ms | 通过 |
| 峰值内存（4.4 s dense 解码） | ≤ 32 MiB | 约 11 MiB | 通过 |
| 峰值内存（60 s dense 解码） | — | 43 MiB | 超过 32 MiB，属长音频增长 |
| i16 WAV 4.4 s | ≤ 50 ms | 约 0.4 ms | 通过 |

注意设计基线只覆盖 4.4 s；本报告额外给出 60 s 与 5 分钟分片场景。
长音频的内存增长主要来自 XML DOM、系数矩阵与 f64 中间缓冲，而不是
解码输出本身。

## 6. 最坏情况

1. **解码吞吐**：`hop=1536` + 满密度 → 11.8× 实时（native），
   10 s 音频 0.87 s；按线性外推 5 分钟约 26 s。
2. **解码内存**：`hop=512` dense 60 s → 42.9 MiB；`hop=1024` 因 16.8 MB
   余弦矩阵，10 s 已 28.5 MiB。
3. **编码吞吐**：白噪声/方波 21–22× 实时（16 kHz 单声道与立体声相同量级）。
4. **编码内存**：44.1/48 kHz 立体声 60 s → 76–79 MiB，为主要内存瓶颈。
5. **元数据解析**：js 目标 probe 10 s 需 75 ms，是 native 的 5.8 倍；
   在只做 probe 的服务端/浏览器场景应单独评估。

## 7. 瓶颈定位与优化建议

按收益排序（均不需要改动数值路径）：

1. **FFT-MDCT（设计 M4）**：解码 IMDCT/OLA 与编码分析 MDCT 都是朴素
   O(N²)，分别占各自总时间的 89% 与 94%。改成 O(N log N) 是唯一能带来
   5–10× 量级提升的改动，且必须重新跑官方 JS 逐样本对拍。
2. **hop > 1024 的流式 OLA**：现路径每帧重建余弦窗，单次乘加成本约为
   矩阵路径的 2.3 倍。可在内存允许时按 k 分块缓存 `basis`（例如 256 个
   k 一块，约 6 MB），在速度与峰值内存之间取折中；或为 1152/1536 提供
   预计算表 + 流式的混合实现。
3. **元数据解析**：dense 解码中 IR 解析占 7.3%（native）/ 11%（wasm）/
   17%（js）。`parse_bins` 里 `split(" ")`、`to_owned()` 与逐 run 数组
   分配可以改为在原始字符串上就地扫描；`extract_audio_payload` 目前会
   复制整段 SVG，可直接在原文上定位。预计可省 30–50% 的解析时间。
4. **编码内存**：`encode_metadata` 保存全部 `spectra`、`mono_samples`
   的 f64 副本与 `signal` 副本。若按 16 帧分段处理并及时释放频谱，
   同时把 `mono_samples` 直接写进 `signal`，60 s 立体声峰值可从约
   79 MiB 降到约 50 MiB；这是纯内存重组，不影响比特级输出。
5. **CLI encode 自检**：每次编码都完整解码一遍（约占 CLI 编码时间的
   30–40%）。若提供 `--no-self-check`（默认仍开启），批处理吞吐可再
   提升约 1.4×；是否接受取决于产品对自检的定位。
6. **解码内存**：dense 60 s 的 43 MiB 中，XML DOM 与 `bins` 系数矩阵占
   大头；流式解析/校验可显著降低长音频峰值，但属于较大改动。
7. **不建议动的地方**：逐样本 f32 回写、递推余弦、`Math.pow` 反量化都是
   与官方 JS 逐位对齐的数值路径；任何“优化”都要先证明 `max_abs = 0`
   的金标对拍仍然成立。

## 8. 复现

```bash
export PATH=$HOME/.moon/bin:$PATH

# 1. 构建（native release）
moon build --release --target native cmd/main bench/main

# 2. 生成夹具（约 733 MiB，/tmp 下，不提交仓库）
./_build/native/release/build/bench/main/main.exe gen /tmp/moon-sine-bench

# 3. 库级 + 阶段级基准
moon bench --release --target native bench/throughput
moon bench --release --target native audio/codeaudio/decode
moon bench --release --target native audio/codeaudio/encode
moon bench --release --target wasm bench/throughput    # moonrun
moon bench --release --target js   bench/throughput    # Node

# 4. 端到端 CLI + 官方 JS 参照（需先拉官方夹具）
bash tools/fetch_official_fixtures.sh
python3 tools/bench_cli.py --fixtures /tmp/moon-sine-bench \
  --skip-library --js-oracle fixtures/official/tea.svg \
  --out /tmp/moon-sine-bench/results.json
```

`tools/bench_cli.py` 会把全部场景写进 `results.json`，并在 stdout 打印
Markdown 表；本文件中的 CLI 数字来自该 JSON 的中位数。

## 9. 已知限制

- 共享虚拟机、无绑核、无频率锁定；绝对数字会随宿主负载漂移，比较时应
  在同一会话内重跑基线。
- 格式上限导致 5 分钟场景按 5 × 60 s 分片，墙钟与吞吐是分片之和；
  单进程峰值 RSS 只代表 60 s 片。
- `moon bench` 的 wasm 目标走 `moonrun`，不是浏览器/Node 的 wasm 运行时；
  js 目标在 Node 22 下运行。
- 官方 JS 解码器拒绝 >2 MB 输入，dense 60 s 无法对比。
- wasm 内存未单独测量（本轮以 native 的 `wait4` 峰值 RSS 为准）。
