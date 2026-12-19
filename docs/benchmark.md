# CodeAudio 性能与内存基线

本文件记录 `feat/codeaudio` 的压测环境、方法、数字与优化建议。第 0 节是
**FFT-MDCT 优化**（`5f7d331` 之后）的对比与开关说明；第 1–9 节保留优化前
的完整基线，两轮测量在同一台机器、同一套脚本下完成，可直接对照。

## 0. FFT-MDCT 优化前后对比

### 0.1 改动与开关

解码 IMDCT/OLA 与编码分析 MDCT 的 O(N²) 余弦路径改成了 O(N log N)：

- `audio/dsp/fft.mbt` 新增 `MdctPlan`：把 MDCT/IMDCT 写成半 bin 移位的
  DFT，一次 M = 2N 点复数 FFT 加前后旋转；M = 2^bits·odd 用 odd 个交错
  子序列的长度 2^bits 子块 FFT 加一级合并实现，允许的 hop 里 odd ∈ {1,3,9}。
- 解码：`DecodeOptions.synthesis` 新增两种模式。
  `BitExact`（**默认**）仍是逐 bin 回写 f32 的 O(N²) 路径，与官方 JS
  逐比特一致；`Fast` 走 FFT-MDCT，CLI 用 `--synthesis fast` 打开。
- 编码：`encode_metadata` 直接改走 `analyze_frame_fft`（保留
  `analyze_frame` 作为参考实现）。编码端没有外部逐比特契约，门禁是
  SNR/确定性，全部保持通过。
- 数值约定不变：无 `2/N` 归一化、每样本每帧回一次 f32、peak 整体缩放。
  变的只是求和顺序，见 0.7。

**为什么默认仍是 `BitExact`**：FFT 改变了 OLA 的求和顺序，与官方 JS
逐 bin 的 `Math.fround` 累加不再逐比特一致，残差等于参考实现自身的
f32 累加噪声。实测有两处超过 1e-6（满密度合成夹具 b 1.79e-6、
L3 往返 1.37e-6 且 48000 样本中 138 个 i16 差 1 LSB）。按“超出容差
不合入”的约定，默认路径保持金标 `max_abs = 0`，FFT 路径以显式开关提供，
`docs/codeaudio-spec.md` 与白盒/金标测试同时覆盖两种模式。

### 0.2 三个必测场景（库级 `moon bench --release`，mean）

| 场景 | native | wasm (moonrun) | js (Node) |
|---|---:|---:|---:|
| dense hop512 60 s 解码 | 930.78 → **138.75 ms**（6.7×） | 1.80 → **0.365 s**（4.9×） | 2.19 → **0.540 s**（4.1×） |
| 单音 16 kHz 60 s 编码（已切换） | 1.75 s → **148.28 ms**（11.8×） | 2.01 → **257.34 ms**（7.8×） | 2.20 → **258.32 ms**（8.5×） |
| dense hop1536 10 s 解码 | 841.34 → **24.88 ms**（33.8×） | 1.06 → **70.04 ms**（15.1×） | 1.00 → **99.01 ms**（10.1×） |

解码两行的“前”是默认 `BitExact` 的实测，“后”是 `--synthesis fast`；
每个场景这一对数字来自同一次 `moon bench`（bench 名后缀 `-fft`），
因此不含跨会话漂移。折算实时倍率（16 kHz 单声道）：

| 场景 | native 前 → 后 | wasm 前 → 后 | js 前 → 后 |
|---|---|---|---|
| dense h512 60 s 解码 | 64.4× → 432× | 33.3× → 164× | 27.4× → 111× |
| 单音 60 s 编码 | 34.3× → 405× | 29.9× → 233× | 27.3× → 232× |
| dense h1536 10 s 解码 | 11.9× → 402× | 9.4× → 143× | 10.0× → 101× |

### 0.3 其余库级场景（native）

默认路径与基线一致（±2%），说明 `BitExact` 没有被改动：

| 场景 | 基线 | 本次默认 | fast |
|---|---:|---:|---:|
| dense h512 1 s 解码 | 17.52 ms | 17.17 ms | — |
| dense h512 10 s 解码 | 157.73 ms | 155.80 ms | — |
| sparse 单音 1 / 10 / 60 s 解码 | 16.14 / 50.92 / 257.59 ms | 15.60 / 51.17 / 259.23 ms | — |
| dense hop128 10 s 解码 | 52.26 ms | 51.32 ms | — |
| dense hop1536 10 s 解码 | 844.37 ms | 841.34 ms | 24.88 ms（33.8×） |
| dense hop512 60 s 解码 | 947.14 ms | 930.78 ms | 138.75 ms（6.7×） |
| probe（只解析）10 s | 13.07 ms | 12.74 ms | — |
| 其中纯 XML 扫描 10 s | 1.62 ms | 1.62 ms | — |

### 0.4 阶段耗时（单帧）

| 阶段 | 优化前 | 优化后 | 倍数 | wasm | js |
|---|---:|---:|---:|---:|---:|
| IMDCT + OLA，hop 512 | 449.19 µs | **27.47 µs** | 16.4× | 65.15 µs | 52.51 µs |
| IMDCT + OLA，hop 1536 | 7.77 ms | **103.95 µs** | 74.8× | 287.02 µs | 165.29 µs |
| 分析 MDCT，hop 512 | 874.28 µs | **26.05 µs** | 33.6× | 54.37 µs | 49.34 µs |
| q9 量化 + run 选择 | 46.90 µs | 45.08 µs | 1.0× | 54.15 µs | 59.85 µs |
| metadata 序列化（188 帧） | 1.13 ms | 1.10 ms | 1.0× | 2.85 ms | 0.72 ms |

hop512 的 IMDCT+OLA 从「512×1024 次乘加 + 逐 bin f32 回写」降到
「1024 点复数 FFT + 1024 次回写」；hop1536 从「逐帧重建 3072 个余弦」
降到 3072 点 FFT，所以流式路径的倍数最大（74.8×）。阶段基准里
`*-naive` 是被替换的旧实现，可在同一进程里直接对照。

优化后的占比（单帧成本 × 帧数折算，native）：

- 解码 dense h512 60 s（1876 帧，fast 138.75 ms）：IMDCT/OLA 51.5 ms（37%）、
  metadata 解析约 80 ms（57%）、反量化 3.6 ms（2.6%）、其余约 4 ms。
- 编码单音 60 s（1876 个分析帧，148.28 ms）：量化 + run 选择 84.6 ms（57%）、
  分析 MDCT 48.9 ms（33%）、序列化 1.1 ms、单声道化与帧缓冲约 5 ms。

瓶颈已从 DSP 变换转移到 **metadata 解析**（解码）与 **q9 量化/run 选择**（编码）。

### 0.5 端到端 CLI（native release）

默认 `BitExact` 的墙钟/内存与基线一致，下表给 `--synthesis fast` 的实测：

| 场景 | 墙钟 默认 → fast | 倍数 | 峰值 RSS 默认 → fast |
|---|---|---:|---|
| dense h512 1 s 解码 | 0.027 → 0.012 s | 2.3× | 10.9 → 11.1 MiB |
| dense h512 10 s 解码 | 0.187 → 0.035 s | 5.3× | 12.3 → 11.0 MiB |
| dense h512 60 s 解码 | 0.978 → 0.172 s | 5.7× | 42.9 → 42.9 MiB |
| dense h512 300 s 解码（5×60 s） | 4.920 → 0.863 s | 5.7× | 43.0 → 43.0 MiB |
| dense h128 10 s 解码 | 0.063 → 0.035 s | 1.8× | 10.9 → 11.1 MiB |
| dense h1024 10 s 解码 | 0.335 → 0.037 s | 9.1× | **28.5 → 11.0 MiB** |
| dense h1536 10 s 解码 | 0.871 → 0.038 s | 22.9× | 10.9 → 11.1 MiB |
| sparse 单音 60 s 解码 | 0.299 → 0.096 s | 3.1× | 23.5 → 22.7 MiB |
| sparse 静音 60 s 解码 | 0.031 → 0.082 s | 0.4× | 21.3 → 18.2 MiB |
| encode 单音 16k mono 60 s | 2.044 → 0.250 s | 8.2× | 29.1 → 31.9 MiB |
| encode 白噪声 16k mono 60 s | 2.755 → 0.387 s | 7.1× | 34.5 → 35.0 MiB |
| encode 44.1k stereo 单音 60 s | 2.158 → 0.363 s | 5.9× | 76.2 → 76.6 MiB |
| encode 48k stereo 白噪声 60 s | 2.834 → 0.497 s | 5.7× | 79.1 → 79.3 MiB |
| probe dense h512 60 s | 0.096 → 0.099 s | 1.0× | 29.8 → 30.0 MiB |

编码行的“默认”也已经是 FFT（编码端没有开关），所以这两列是优化前
基线 vs 现在的对比。两点说明：

- **hop 1024/1536 的内存**：优化前要建 1024×2048 的余弦矩阵（hop=1024
  约 16.8 MB），现在只有几张 M 点表，10 s 解码回到进程基线 11 MiB。
- **静音解码变慢**（0.031 → 0.082 s）：优化前振幅全 0 时 OLA 直接跳过
  整个 k 循环，几乎零成本；FFT 版本对每帧固定做一次变换。这是拿最坏
  情况的稳定性换零信号的特例优化，绝对时间仍在 0.1 s 内，修法见第 7 节。

### 0.6 与官方 JS 解码器同场景对比

| 场景 | 本仓 CLI（`--synthesis fast`） | 官方 JS | 比值 |
|---|---:|---:|---:|
| dense h512 1 s | 0.012 s | 0.184 s | 15.3× |
| dense h512 10 s | 0.035 s | 0.404 s | 11.5× |
| sparse 单音 10 s | 0.025 s | 0.224 s | 9.0× |
| sparse 单音 60 s | 0.096 s | 0.538 s | 5.6× |
| sparse 白噪声 60 s | 0.103 s | 1.296 s | 12.6× |

优化前同场景的比值是 5.8× / 2.1× / 3.5× / 1.7× / 1.4×。

### 0.7 正确性（逐样本对照官方 JS）

| 夹具 | 样本数 | 默认 `BitExact` | `Fast` max_abs | `Fast` mean_abs |
|---|---:|---:|---:|---:|
| 合成 a（hop 512 稀疏） | 4096 | 0 | 4.02e-7 | — |
| 合成 b（hop 1024 满密度 + 限幅） | 4096 | 0 | 1.79e-6 | — |
| 合成 c（hop 128 三段） | 4096 | 0 | 3.58e-7 | — |
| `tea.svg`（4.4 s，hop 512） | 70400 | 0 | 9.54e-7 | 2.18e-8 |
| `蜡笔小新.svg`（7.509 s，hop 1024） | 120150 | 0 | 5.22e-7 | 1.65e-8 |
| L3 往返（本仓编码 → 官方 JS 解码 vs 本仓解码） | 48000 | 0 | 1.37e-6 | 1.06e-7 |

`Fast` 的残差不是算法误差，而是**参考实现自身的 f32 累加噪声**：官方
JS 在 OLA 里对每个 bin 单独 `Math.fround` 回写（满密度帧每样本 1024 次），
FFT 版本整帧算完后每样本每帧只回写一次，结果更接近 f64 精确值。因此
**逐比特一致的性质在 `Fast` 下必然消失**，且残差的上界由参考实现决定，
任何等价但重排求和顺序的实现都无法低于它。

两处超过 1e-6，按设计 L1 的“相对误差 ≤ 1e-6 或 i16 逐样本一致”也都不
完全满足：

- 合成夹具 b：1.79e-6 = 30 ULP（f32），相对限幅前峰值 1.82 为 9.8e-7；
  4096 样本中 14 个 i16 差 1 LSB。
- L3 往返：1.37e-6，相对峰值 0.55 为 2.5e-6；48000 样本中 138 个 i16
  差 1 LSB（0.29%，−113 dB）。

这就是默认路径保持 `BitExact` 的原因。若产品能接受「约 1e-6 的 f32
残差、个别 i16 差 1 LSB」，把 `DecodeOptions::default()` 的 `synthesis`
改成 `Fast`（或 CLI 默认加 `--synthesis fast`）即可获得 0.2 节的 4–34×。

复现：

```bash
# 默认（逐比特）
bash tools/verify_official.sh

# fast 路径
./_build/native/release/build/cmd/main/main.exe decode fixtures/official/tea.svg \
  --format f32 --synthesis fast -o /tmp/tea-fast.f32 --force
python3 tools/compare_f32.py /tmp/moon-sine-codeaudio/tea-gold.f32 /tmp/tea-fast.f32
```

### 0.8 结论

- FFT-MDCT 的变换本身达标：单帧 IMDCT/OLA 16.4×、流式 74.8×、分析
  MDCT 33.6×；三个必测场景 fast 路径 native 6.7×/11.8×/33.8×，
  wasm 4.9×/7.8×/15.1×，js 4.1×/8.5×/10.1×。wasm/js 提升小一些，
  因为托管后端的分配与 GC 占比更高。
- 编码端已切换，全部 SNR/确定性门禁通过；解码端默认保持 `BitExact`
  以满足金标 1e-6，`Fast` 作为显式开关（库选项 + CLI flag）。
- 变换不再是瓶颈：解码剩下的主要成本是 metadata 解析（57%），编码剩下
  的主要成本是 q9 量化与 run 选择（57%）。下一步优化应针对这两处，
  见第 7 节更新后的建议。
- 峰值内存：fast 路径下 hop 1024/1536 的余弦矩阵消失（10 s 解码从
  28.5 → 11.0 MiB）；60 s 解码的 43 MiB 与立体声编码的 79 MiB 不变，
  仍由 XML DOM、系数矩阵与 PCM/重采样缓冲决定。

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

以下按收益排序，并标注第 0 节优化之后的现状：

1. ~~**FFT-MDCT（设计 M4）**~~ **已实现（第 0 节）**：解码 IMDCT/OLA 与
   编码分析 MDCT 改走 O(N log N)，三个必测场景 fast 路径 native 6.7–34×。
   编码端已默认切换；解码端因为金标 1e-6 由 `DecodeOptions.synthesis`
   控制（默认 `BitExact`）。若要默认提速，需要先在 0.7 的残差上做产品
   取舍；技术上没有既保持逐比特又降低复杂度的办法。剩下的问题是
   wasm/js 上分配与 GC 的占比，以及下面第 2、3 条。
2. **q9 量化与 run 选择**（新的编码瓶颈，52%）：`best_row_gain` 会对整帧
   做 9 次 `quantization_error` 全扫描（9×hop 次开方/乘法），而峰值只在
   0 dB 附近抖动。可先在一个子集（如每 8 个 bin 取 1 个）上粗搜，再对
   候选增益精算；或把 10 个量化电平做成查表（precomputed 平方表）避免
   逐 bin `sqrt`。预计省 30–50% 的量化时间。
3. **元数据解析**（新的解码瓶颈，57%）：`parse_bins` 里 `split(" ")`、
   `to_owned()` 与逐 run 数组分配可以改为在原始字符串上就地扫描；
   `extract_audio_payload` 目前会复制整段 SVG，可直接在原文上定位。
   预计可省 30–50% 的解析时间。
4. **编码内存**：`encode_metadata` 保存全部 `spectra`、`mono_samples`
   的 f64 副本与 `signal` 副本。若按 16 帧分段处理并及时释放频谱，
   同时把 `mono_samples` 直接写进 `signal`，60 s 立体声峰值可从约
   79 MiB 降到约 50 MiB；这是纯内存重组，不改变数值路径。
5. **CLI encode 自检**：每次编码都完整解码一遍（约占 CLI 编码时间的
   30–40%）。若提供 `--no-self-check`（默认仍开启），批处理吞吐可再
   提升约 1.4×；是否接受取决于产品对自检的定位。
6. **解码内存**：dense 60 s 的 43 MiB 中，XML DOM 与 `bins` 系数矩阵占
   大头；流式解析/校验可显著降低长音频峰值，但属于较大改动。
7. **仍不建议动的地方**：每样本 f32 回写、`Math.pow` 反量化、随机数
   消耗顺序都是与官方 JS 对齐的数值路径；改动前要先看第 0.7 节的
   `max_abs`，逐比特一致的性质已经因为 FFT 的求和顺序不再成立。
8. **静音特例**：优化前振幅全 0 的帧在 OLA 里直接跳过，`Fast` 路径每帧
   仍做一次 FFT，静音 60 s 解码从 0.031 s 变成 0.082 s。若要找回这
   50 ms，可以在 `frame_amplitudes` 全零时跳过 `plan.inverse`（输出为 0，
   语义不变），属于低风险的小改动。

## 8. 复现

```bash
export PATH=$HOME/.moon/bin:$PATH

# 1. 构建（native release）
moon build --release --target native cmd/main bench/main

# 2. 生成夹具（约 733 MiB，/tmp 下，不提交仓库）
./_build/native/release/build/bench/main/main.exe gen /tmp/moon-sine-bench

# 3. 库级 + 阶段级基准
moon bench --release --target native bench/throughput   # 含 decode-*-fft
moon bench --release --target native audio/codeaudio/decode
moon bench --release --target native audio/codeaudio/encode
moon bench --release --target wasm bench/throughput    # moonrun
moon bench --release --target js   bench/throughput    # Node
moon bench --release --target wasm audio/codeaudio/decode audio/codeaudio/encode
moon bench --release --target js   audio/codeaudio/decode audio/codeaudio/encode

# 4. 端到端 CLI + 官方 JS 参照（需先拉官方夹具）
bash tools/fetch_official_fixtures.sh
python3 tools/bench_cli.py --fixtures /tmp/moon-sine-bench \
  --skip-library --js-oracle fixtures/official/tea.svg \
  --out /tmp/moon-sine-bench/results.json
```

`tools/bench_cli.py` 会把全部场景写进 `results.json`，并在 stdout 打印
Markdown 表；本文件中的 CLI 数字来自该 JSON 的中位数。CLI 默认走
`BitExact`；0.5 节的 fast 数字来自同一脚本在“FFT 为默认路径”时的一轮
测量，脚本目前不支持附加参数，复现时给 `decode`/`convert` 加
`--synthesis fast` 后手工取中位即可。

## 9. 已知限制

- 共享虚拟机、无绑核、无频率锁定；绝对数字会随宿主负载漂移，比较时应
  在同一会话内重跑基线。
- 格式上限导致 5 分钟场景按 5 × 60 s 分片，墙钟与吞吐是分片之和；
  单进程峰值 RSS 只代表 60 s 片。
- `moon bench` 的 wasm 目标走 `moonrun`，不是浏览器/Node 的 wasm 运行时；
  js 目标在 Node 22 下运行。
- 官方 JS 解码器拒绝 >2 MB 输入，dense 60 s 无法对比。
- wasm 内存未单独测量（本轮以 native 的 `wait4` 峰值 RSS 为准）。
