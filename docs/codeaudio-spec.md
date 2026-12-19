# CodeAudio 规格锁定与 M0/M1 实现说明

本文件记录 M0 的实测结论与 M1 的交付边界。所有结论均来自官方示例
（QwenLM/Qwen-SVG，`01doreameng.svg` / `蜡笔小新.svg`）内嵌的 JS 解码器，
不是设计文档中的推测值。

## 1. 工具链与门禁

实测版本：

```text
moon 0.1.20261207 (454d7df 2026-12-07)
moonc v1.0.0-rc2+ca74ebe6d (2026-12-04)
moonrun 0.1.20261207 (454d7df 2026-12-07)
```

门禁命令与结果：

```bash
moon check --deny-warn      # 通过
moon fmt --check            # 无差异
moon test --target all      # 59 tests × 4 targets 全部通过
moon run cmd/main -- probe fixtures/official/tea.svg
```

## 2. 锁定的 metadata schema

音频元素位于 SVG 中，可以是用 `<metadata>` CDATA 包裹的导出块（官方示例）
或直接内联：

```xml
<audio xmlns="urn:audio-mdct"
       profile="mdct-r16000-h512-q9-legacybg"
       rate="16000" samples="70400" duration="4.4s"
       noiseGain="0.5" peak="0.99">
  <g id="mdct-main">
    <g at="0s" gainDb="-32">
      <cosine at="0s" gainOffsetDb="0" bins="18:7,7 38:-6 57:-6,-6"/>
      ...
    </g>
    ...
  </g>
  <g id="stochastic-background">
    <band lo="0" hi="10" knots="0s:-72 0.128s:-61 0.256s:-66"/>
    ... 共 11 个 band ...
  </g>
</audio>
```

硬性结构：

- `<audio>` 必须恰好有两个 `<g>` 子元素，`id` 分别为 `mdct-main` 和
  `stochastic-background`；所有元素继承 `urn:audio-mdct` 命名空间。
- 属性名大小写敏感；`profile`、`rate`、`samples`、`duration`、`noiseGain`、
  `peak` 全部必填。
- `main` 的段 `<g at gainDb>` 起点必须是 16 帧的整数倍且严格递增；
  每段最多 16 行 `<cosine at gainOffsetDb bins>`，行帧严格递增且落在段内。
- `background` 必须恰好 11 个 `<band lo hi knots>`，`lo/hi` 必须等于
  由 profile 推导出的 bin 边界。

### 2.1 时间戳

`^(?:0|[1-9]\d*)(?:\.\d{1,7})?s$`；换算为帧后必须落在 hop 网格上：
`frame = round(value * rate / hop)`，且 `value * rate / hop` 必须是整数。
行、段、knot 的时间戳都不能超出合成帧数。

### 2.2 profile

```text
^mdct-r(16000|24000)-h(\d+)-q9-legacybg$
```

- `rate` 仅 16000 / 24000，且 `<audio rate>` 必须与 profile 中的 rate 一致。
- 允许的 hop 不是 2 的幂集合，而是：
  `{128,192,256,384,512,576,768,1024,1152,1536}`。
- 量化器固定 `q9`；legacybg 是唯一噪声模式。

### 2.3 samples / duration

- `samples` 为 `1..1_440_000` 的严格十进制整数。
- `duration` 匹配 `^(?:0|[1-9]\d*)(?:\.\d+)?s$`，并且
  `|duration * rate - samples| <= 0.002`。

## 3. 四个阻塞问题的结论

### Q1 metadata 精确 schema

见第 2 节。关键差异：不是“任意 XML/CDATA”，而是固定命名空间、固定两层
`<g>`、固定 11 个 `<band>`、每 16 帧一个 `<g>` 段。官方示例的金标解码器
按 `track.children[0/1]` 直接取两层，因此顺序和数量都必须精确。

### Q2 xorshift 消耗顺序与噪声分布

- 种子 `73421`，xorshift32：
  `seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5`。
- 消耗顺序：帧外层 `t = 0..frameCount-1`，band 内层 `b = 0..10`，
  再按 `k = edges[b]..edges[b+1]-1`；只有 `bins[t*hop+k] == 0` 的 bin
  才消耗一次随机数。显式写入的 0 仍会被噪声覆盖（判断条件是值是否为 0，
  不是“是否被显式写过”）。
- 映射到 `[-1, 1)`：`(seed >>> 0) / 2147483648 - 1`。
- 噪声幅度：`gain <= -100 ? 0 : noiseGain * 10^(gain/20) * sqrt(3)`，
  再乘以 `[-1, 1)` 随机数；不乘 frames 的 q9 幅度。

### Q3 IMDCT 归一化常量

官方解码器**没有** `2/N` 或 `1/N` 归一化。合成公式就是

```text
w[r]       = sin(pi * (r + 0.5) / (2N))
basis[k][r]= w[r] * cos(pi * (k + 0.5) / N * (r + 0.5 + N/2))
mix[t*N+r] += amplitude[k] * basis[k][r]
```

`N = hop`，`r = 0..2N-1`。官方 JS 解码器在每次累加后显式回到 f32：
`mix[i] = fround(mix[i] + amplitude * basis)`；余弦值按 JS 的递推生成
（`current/next` 差分），不是逐点调用 `cos`。

本仓同时实现了 **FFT 等价路径**（`audio/dsp/fft.mbt`）：MDCT/IMDCT 改写成

```text
X[k] = Re{ e^{iθ_k} · Σ_r (x[r]·e^{iπr/M})·e^{i2πkr/M} },  θ_k = π(k+0.5)(N+1)/M
y[r] = Re{ e^{iπr/M} · Σ_{k<N} (X[k]·e^{iθ_k})·e^{i2πkr/M} },  M = 2N
```

即一次 M 点复数 FFT 加前后旋转，与上面的余弦定义在 1e-12 量级内一致
（白盒测试 `audio/dsp/fft_wbtest.mbt` 对 10 个允许 hop 逐点对拍）。

- 解码：`DecodeOptions.synthesis` 默认 `BitExact`（逐 bin f32，逐比特
  一致），`Fast` 走 FFT（`--synthesis fast`）。两者差别只在求和顺序：
  官方实现逐 bin 累加，FFT 版本整帧算完后每样本每帧回写一次 f32。
  峰值语义、每步回 f32、无 `2/N` 归一化都不变。`Fast` 与官方 JS 的残差
  是参考实现自身的 f32 累加噪声（最坏 30 ULP，见 7.1/7.2）。
- 编码：分析 MDCT 已默认走 FFT（编码端没有外部逐比特契约）。

`audio/dsp/mdct.mbt` 保留原 O(N²) 余弦实现，作为解码默认路径与对拍参考。

### Q4 peak 限幅语义

- `peak` 只允许 `0` 或 `0.99`；`0` 表示不限幅。
- 计算完整输出（f32）的峰值 `P`；若 `P > peak`，对**整个输出**乘
  `peak / P`，再逐样本回到 f32；不是逐样本 clip。
- `<audio peak="0.99">` 的官方示例确实会触发整体缩放。

## 4. M0 问题清单（Q1–Q11）

| 编号 | 问题 | 结论 |
|---|---|---|
| Q1 | metadata 精确 schema | 见第 2 节；固定命名空间/两层 g/11 band |
| Q2 | profile 语法 | `mdct-r{16000,24000}-h{hop}-q9-legacybg`，rate 必须与属性一致 |
| Q3 | 允许的 hop/rate | hop 10 个固定值；rate 仅 16000/24000 |
| Q4 | band 边界公式 | `clamp(0, hop, ceil(hz*2*hop/rate - 0.5))`，11 band / 12 边界 |
| Q5 | 噪声随机数与分布 | xorshift32，seed 73421，按帧→band→bin 消耗；`[-1,1)`；乘 `sqrt(3)` |
| Q6 | IMDCT 归一化 | 无 `2/N`；逐 bin f32 回写为默认，FFT 等价路径可选 |
| Q7 | 帧数与 OLA | 合成帧数 `ceil(samples/hop)+1`；写到 `t*hop`；丢弃前 `hop` 个样本 |
| Q8 | peak 语义 | 峰值超阈值时整体缩放；阈值仅 0 / 0.99 |
| Q9 | duration/samples | 相对误差 ≤ 0.002；samples 上限 1,440,000 |
| Q10 | bin run 语法 | 空格分隔；`first:v,...`；1..16 个 -9..9；不跨粗边界 |
| Q11 | 包与目标可用性 | 见第 6 节；核心零第三方依赖，CLI 仅 native+wasm |

## 5. 库 API（M1）

错误类型统一为 `CodeAudioError`，CLI 退出码由它映射。MoonBit 1.0 的
`moon check --deny-warn` 会把返回 `Result[T, E]` 的可失败函数判为
`result_error_return`，因此公开 API 使用 checked error（`raise`），
`.mbti` 是实际契约：

```moonbit
pub fn decode_svg(String, options~ : DecodeOptions) -> DecodedAudio raise CodeAudioError
pub fn decode_metadata(String, options~ : DecodeOptions) -> DecodedAudio raise CodeAudioError
pub fn probe_svg(String, options~ : DecodeOptions) -> StreamInfo raise CodeAudioError
pub fn wav_encode(Pcm, options~ : WavEncodeOptions) -> Bytes raise AudioError
pub fn wav_decode(Bytes, options~ : WavDecodeOptions) -> Pcm raise AudioError
```

`DecodeOptions`：`strict`（默认 true）、`apply_peak_limit`（默认 true）、
`max_metadata_bytes`（默认 8 MiB）、`synthesis`（默认 `BitExact`，可选
`Fast` 走 FFT-MDCT）。`DecodedAudio` 包含 f32 mono `Pcm`
与 `DecodeReport`（`StreamInfo`、限幅前峰值、是否限幅、warnings）。

`StreamInfo.frames` 是元数据声明的 `ceil(samples/hop)`；合成内部还会多算
一帧（`ceil(samples/hop)+1`）用于尾部 OLA。

## 6. 包可用性与目标矩阵（本机实测）

核心库零第三方依赖；`moon.mod` 没有新增 import。`moon test --target all`
的 87 个测试在 wasm / wasm-gc / js / native 四个目标全部通过。

| 包 | 目标 | 说明 |
|---|---|---|
| `audio/pcm`、`audio/dsp`、`audio/codeaudio/*` | 全部 4 目标 | 纯 core，无 FFI、无平台文件 |
| `audio/container/wav` | 全部 4 目标 | 独立格式适配器，仅依赖 `pcm` 与 core buffer |
| `cmd/main` | native + wasm | 文件 IO 用 `moonbitlang/core/async/fs`；wasm 走 runtime |
| `cmd/main` (wasm-gc/js) | 不支持 | 同步 `fn main` 使用 async stdio 需要额外 async 运行时；用 `supported_targets = "native+wasm"` 显式排除 |

M1 不需要任何第三方编解码包（无 `moonwavkit` 等），因此 Q11 的“README
结论”不构成 M1 阻塞；M2+ 的 M4A/Ogg 适配器再按设计 6.6 节独立评估。

## 7. 对拍与测试

### 7.1 官方示例（完整长度，逐样本）

| 样本 | 样本数 | max_abs（默认） | max_abs（`Fast`） | 结果 |
|---|---:|---:|---:|---|
| `tea.svg`（4.4s，hop 512） | 70400 | 0 | 9.54e-7 | 默认逐比特；fast ≤ 1e-6 |
| `蜡笔小新.svg`（7.509s，hop 1024） | 120150 | 0 | 5.22e-7 | 默认逐比特；fast ≤ 1e-6 |

默认路径与官方 JS 逐比特一致；`Fast`（FFT-MDCT）的残差来自官方解码器
逐 bin 的 f32 累加噪声——`tools/compare_f32.py` 的 `differing` 计数接近
全长，但平均误差只有 1e-8 量级。

复现：

```bash
bash tools/fetch_official_fixtures.sh
bash tools/verify_official.sh
```

`fixtures/official/` 与 `fixtures/golden/` 已在 `.gitignore` 中；仓库只提交
合成夹具、金标内嵌数据与脚本。

### 7.2 合成夹具（提交在仓库内）

| 夹具 | hop | samples | 特征 | max_abs（默认 / `Fast`） |
|---|---:|---:|---|---|
| `a-hop512-sparse.svg` | 512 | 4096 | 稀疏 bins + 噪声 | 0 / 4.02e-7 |
| `b-hop1024-dense.svg` | 1024 | 4096 | 稠密 bins + peak 限幅 | 0 / 1.79e-6（30 ULP，相对峰值 9.8e-7） |
| `c-hop128-segments.svg` | 128 | 4096 | 3 段 / 33 帧 / 显式 0 | 0 / 3.58e-7 |

金标由官方 JS 解码器生成，内嵌在
`audio/codeaudio/decode/fixtures/fixtures.mbt`；测试在四个目标上同时断言
两种模式：默认路径要求 `max_abs = 0`，`Fast` 路径 a/c 用 1e-6、b 用 2e-6。
b 是满密度 + 限幅前峰值 1.82 的最坏情况，绝对残差 1.79e-6 全部来自官方
实现自身的 f32 累加顺序。hop=1536 的 FFT 路径由
`audio/dsp/fft_wbtest.mbt` 与 CLI 抽查覆盖。

### 7.3 负例

覆盖：非法 hop、q8、非法 rate、rate 不一致、band 边界、run 跨边界、
run > 16、bin 越界、run 越界、量化码越界、段起点不在 16 帧网格、
时间戳不在 hop 网格、帧数越界、重复帧、duration 不一致、非法 peak、
noiseGain 越界、缺字段、knot 起点非 0、无 audio、XML 不匹配（带位置）、
DOCTYPE、`<metadata>` CDATA 包裹。

### 7.4 其他

- 确定性：同一输入两次解码逐样本相等。
- WAV：i16 头/往返、f32 精确往返、坏头、截断数据。
- XML：属性、实体、CDATA、命名空间查找、mismatch 行列号、DOCTYPE。
- profile：10 个 hop、三组 band 边界、帧数、非法规格。
- quant / noise：q9 反量化、`sqrt(3)` 包络、xorshift 前 5 个值。

## 8. CLI

```text
audio decode  <input.svg|-> [-o out] [--format wav|f32] [--synthesis bitexact|fast]
                            [--json] [--strict] [--no-peak-limit]
audio probe   <input.svg|-> [--json]
audio encode  <input.wav|-> [-o out.svg] [--template tpl.svg] [--rate 16000] [--hop 512]
                            [--q 9] [--max-coeff 96] [--json] [--force]
audio convert <input> <output> [--json] [--force]
```

退出码（与设计文档 8.3 一致）：`0` 成功；`2` 用法/选项错误；`3` 输入不可读；
`4` 容器或元数据畸形；`5` 不支持的格式/profile/参数；`6` 解码或语义校验失败；
`7` 编码失败或自检不达标；`8` 输出写失败或已存在且未加 `--force`；`9` 内部错误。
XML 错误消息包含 `line X, column Y`，`--json` 同时给出 `line`/`column` 字段。

## 9. M2：从 WAV 编码

### 9.1 重采样（`audio/resample`）

- 多相 Kaiser 窗 sinc FIR；`Balanced` 每相 64 taps、β=8.6，`LowLatency` 32、
  `HighQuality` 128。
- 截止 `0.45·min(fs_in, fs_out)`，两端零延拓，输出帧数
  `ceil(N_in·fs_out/fs_in)`；同速率直通（逐样本复制）。
- 立体声下混 `(L+R)/2`（`ResampleOptions.channels = 1`）。
- 实测：1 kHz 44.1k/48k → 16k 的 SNR 均 > 60 dB；12 kHz 输入抑制 > 60 dB。

### 9.2 编码（`audio/codeaudio/encode`）

- 帧对齐：`z = [0]*(hop) ++ x ++ 尾部补零`，`z` 长度 `F·hop + 2·hop`；
  分析帧与解码端合成帧一一对应（解码输出 `mix[hop+i]`）。
- 分析 MDCT 缩放 `2/N`，余弦与解码端相同的递推路径；不加窗后再乘窗。
- 增益：格式只接受**整数 dB**（官方 `integer()` 校验），因此每行围绕
  `20·log10(peak)` 在 ±4 dB 内搜索整数增益，取系数域平方误差最小者；
  段增益取段内首行增益，行偏移可正可负（`[-260, 260]` 内）。
- q9 量化与 run 选择：预算 96 系数/帧、最多 8 个 run、run ≤ 16、
  不跨 `hop/16`、`hop/4`、`hop/2`、`hop`。
- 噪声包络：只统计未显式编码（`q=0`）的 bin；每段 11 个 knot，存
  `20·log10(residual_rms / noiseGain)`（解码端 `noiseGain·10^(dB/20)` 即 RMS）。
- 序列化：CDATA 内容按官方结构包一层
  `<svg><metadata><audio …></audio></metadata></svg>`，保证官方 JS 解码器
  能直接解析；元数据内不出现 `]]>`。
- 时间戳：只用 `hop/rate` 可精确表示的十进制（≤7 位小数）；例如
  `rate=24000, hop=512` 无法表示，编码前即报 `UnsupportedProfile`（退出 5）。

### 9.3 实测验收

| 项 | 结果 |
|---|---|
| R-01 440 Hz 3 s | 26.47 dB（≥ 24） |
| R-02 20 Hz–7.9 kHz 扫频 | 最差 23.66 dB（≥ 18） |
| R-04 静音 | 全零样本 |
| R-05 满幅方波 | peak = 0.99（≤ 1） |
| R-06 44.1k 立体声 | 26.38 dB（≥ 20） |
| 无量化分析/合成往返 | ≥ 90 dB |
| 官方 JS 解码本仓 SVG（L3，默认） | 与本案解码 `max_abs = 0`；对源 WAV 26.47 dB |
| 官方 JS 解码本仓 SVG（L3，`Fast`） | `max_abs = 1.37e-6`，48000 样本中 138 个 i16 差 1 LSB |
| 确定性 | 同输入两次编码字节一致 |

复现：

```bash
bash tools/verify_encode_oracle.sh
```

## 10. 已知边界（M2 之后）

- 整数 dB 增益是格式硬约束（官方解析器只认整数），0.1 dB 的
  `gain_step_db` 只用于估计增益的取整步长，最终仍落到 1 dB 网格。
- `rate=24000` 只能配 `hop` 有 3 因子的组合（192/384/576/768/1152/1536）；
  128/256/512/1024 的时间戳不是有限小数。
- CLI 的 `encode`/`convert` 只处理 WAV 输入；其他容器留给适配器里程碑。
- 编码自检：结构字段（profile/rate/hop/samples/frames）必须一致、峰值 ≤ 1，
  非静音输入要求 SNR ≥ -3 dB（宽带噪声本身只有约 0 dB，阈值用于捕获对齐/
  序列化错误）；静音输入跳过 SNR，只检查输出峰值。
- 仍不做流式编码；`moon test --target all` 覆盖库与 CLI 编译。

## 11. 性能基线

压测环境、夹具矩阵、吞吐/内存数字与优化建议见
[benchmark.md](benchmark.md)。基准脚本位于 `bench/`（库级与阶段级
`moon bench`）与 `tools/bench_cli.py`（端到端 CLI 与峰值 RSS）。
