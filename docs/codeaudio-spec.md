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

`N = hop`，`r = 0..2N-1`。每次累加都显式回到 f32：
`mix[i] = fround(mix[i] + amplitude * basis)`，与 JS `Math.fround` 一致。
余弦值按 JS 的递推生成（`current/next` 差分），不是逐点调用 `cos`。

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
| Q6 | IMDCT 归一化 | 无 `2/N`；f32 逐次累加；递推余弦 |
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
`max_metadata_bytes`（默认 8 MiB）。`DecodedAudio` 包含 f32 mono `Pcm`
与 `DecodeReport`（`StreamInfo`、限幅前峰值、是否限幅、warnings）。

`StreamInfo.frames` 是元数据声明的 `ceil(samples/hop)`；合成内部还会多算
一帧（`ceil(samples/hop)+1`）用于尾部 OLA。

## 6. 包可用性与目标矩阵（本机实测）

核心库零第三方依赖；`moon.mod` 没有新增 import。`moon test --target all`
的 59 个测试在 wasm / wasm-gc / js / native 四个目标全部通过。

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

| 样本 | 样本数 | max_abs | 结果 |
|---|---:|---:|---|
| `tea.svg`（4.4s，hop 512） | 70400 | 0.0 | 逐比特一致 |
| `蜡笔小新.svg`（7.509s，hop 1024） | 120150 | 0.0 | 逐比特一致 |

复现：

```bash
bash tools/fetch_official_fixtures.sh
bash tools/verify_official.sh
```

`fixtures/official/` 与 `fixtures/golden/` 已在 `.gitignore` 中；仓库只提交
合成夹具、金标内嵌数据与脚本。

### 7.2 合成夹具（提交在仓库内）

| 夹具 | hop | samples | 特征 | 金标 |
|---|---:|---:|---|---|
| `a-hop512-sparse.svg` | 512 | 4096 | 稀疏 bins + 噪声 | 4096 样本，逐比特一致 |
| `b-hop1024-dense.svg` | 1024 | 4096 | 稠密 bins + peak 限幅 | 4096 样本，逐比特一致 |
| `c-hop128-segments.svg` | 128 | 4096 | 3 段 / 33 帧 / 显式 0 | 4096 样本，逐比特一致 |

金标由官方 JS 解码器生成，内嵌在
`audio/codeaudio/decode/fixtures/fixtures.mbt`；测试在四个目标上以 `max_abs <= 1e-6`
断言。另用临时 hop=1536 夹具验证了流式 OLA 路径，结果同样逐比特一致。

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
audio decode <input.svg|-> [-o out] [--format wav|f32] [--json] [--strict] [--no-peak-limit]
audio probe  <input.svg|-> [--json]
```

退出码：`0` 成功；`1` 用法错误；`2` metadata 不存在；`3` XML/metadata
畸形或超限；`4` 契约/校验失败；`6` IO 失败。XML 错误消息包含
`line X, column Y`，`--json` 同时给出 `line`/`column` 字段。

## 9. 已知边界（M1 不做）

- 只实现 M1：不做 `sine/m4a/ogg` 等格式适配器、不做转码/响度/声道/采样率转换。
- 不做流式解码；metadata 一次性解析，上限 8 MiB（可配置）。
- XML 扫描器只支持默认命名空间，不支持 `xmlns:prefix` 限定名；拒绝
  DOCTYPE/ENTITY（与官方一致）。
- `hop > 1024` 使用 O(hop) 内存的流式 OLA，避免 `hop=1536` 时约 75 MB
  的 basis 缓存；速度换内存，数值仍与官方一致。
- wasm-gc/js CLI 不支持文件 IO；库本身在四个目标上可用。
