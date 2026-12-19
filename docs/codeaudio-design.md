# CodeAudio 音频编解码方案（设计稿）

- 版本：v0.1（设计阶段，未实现）
- 日期：2026-12-19
- 范围：仅音频。SVG 渲染、CJK、字体、播放器 UI 均不在本方案内
- 状态：设计 + 生态调研结论。**本次不改仓库代码**
- 适用仓库：`allenli178/moon-sine`（module `allenli178/moon-sine`）

---

## 0. 结论速览

### 0.1 一句话回答「能否支持多种音频格式」

**能，但必须分层：核心链路（CodeAudio 解码/编码 + WAV/AIFF）用零依赖纯 MoonBit 做全目标覆盖；MP3/FLAC/Vorbis 靠生态里的纯 MoonBit 包，编译目标按包的实际能力裁剪；OGG/Vorbis 编码和 AAC/M4A 在默认构建里不做。**

具体分三档（详见第 4 节矩阵）：

| 档位 | 含义 | 包含格式 |
|---|---|---|
| **Tier 1** | 零依赖纯 MoonBit，四目标（wasm / wasm-gc / js / native）立刻可做 | CodeAudio SVG 读写、WAV 读写、AIFF/AIFC 读写、PCM 重采样 |
| **Tier 2** | 依赖生态纯 MoonBit 包，编译目标受包限制 | MP3 读、MP3 写、FLAC 读、FLAC 写、Ogg Vorbis 读 |
| **Tier 3** | 需要 FFI、或生态无可用实现、或许可证/专利不可接受 | Ogg Vorbis 写、AAC-LC 读写、M4A/MP4 读写、ALAC、多声道 Opus、Opus 写 |

### 0.2 三条关键判断

1. **WAV/AIFF 不应该引入依赖。** 生态里 `Ridge-Lab/moonwavkit` 质量不错（MIT，四目标），但 WAV/AIFF 的读写只是几百行确定性代码，自研可以保证四目标、零依赖、字节级可控，避免把 CI 的 `moon test --target all` 绑到第三方包的目标矩阵上。
2. **MP3/FLAC/Vorbis 的「读」在纯 MoonBit 下已经成立，这不是设想。** 本次实际查到了 `enanandesu/mp3@0.1.0`（四后端）、`LL728/moonvorbis@0.1.11`、`0717lee/moonflac@0.3.4`、`Xcsa-ee/moonflac@0.3.5`、`CXREN/flac@0.1.0`，均为 Apache-2.0、零 C 依赖，并有与参考实现逐样本/相关系数对拍的证据。
3. **真正做不到的是「写」这一侧的两项：Ogg Vorbis 编码、以及脱离 LGPL 的 AAC。** 前者在 mooncakes 上没有任何实现；后者只有 `milkbobo/ffmpeg-moonbit@0.5.0`（纯 MoonBit 移植、**仅 wasm 目标**、**LGPL-2.1-or-later**、且 README 自带 AAC 专利提示）。这不是 MoonBit 语言能力问题，是生态缺口 + 规范复杂度（Vorbis 码本训练、AAC 心理声学模型）。

### 0.3 对现有仓库/CI 的影响（先说结论）

- 本设计**不需要改动** `moon-sine.mbt`、`cmd/main/main.mbt` 与 `.github/workflows/stable_check.yml` 的任何门禁。
- 核心包保持**零第三方依赖**，因此现有 `moon check --deny-warn`、`moon fmt` 零差异、`moon test --target all`、`moon test --target all --release` 四条门禁都能继续绿。
- 第三方格式适配器放在**独立 moon 模块**（`adapters/`，自带 `moon.mod`），不进入根模块的 `moon test --target all`，避免某个包不支持 legacy `wasm` 就拖垮主 CI（详见 13.2）。

---

## 1. 范围与约束

### 1.1 在范围内

- CodeAudio 元数据的解析、解码到 PCM、PCM 编码回元数据；
- PCM 中间层与格式转换；
- WAV / AIFF 读写；
- 容器嗅探与格式分发表；
- CLI（`cmd/main`）的命令、参数、退出码；
- 与官方 JS 解码器的兼容性验证方法；
- 多格式可行性矩阵与依赖策略。

### 1.2 不在范围内

- SVG 的渲染、布局、DOM/CSS、字体/CJK；
- 播放器 UI、设备输出（native 播放需要 `cpal`/`rodio` 这类 FFI，且只有 native 目标，明确不做）；
- 流式网络协议、DRM、HLS/DASH；
- 视频。

### 1.3 硬约束（来自仓库与团队规范）

| 约束 | 说明 | 设计应对 |
|---|---|---|
| 纯 MoonBit、无第三方依赖（当前） | `moon.mod` 目前 `import` 为空 | 核心保持零依赖；依赖只进独立适配器模块 |
| 默认目标 `wasm` | `preferred_target = "wasm"` | 核心不写任何目标特化代码 |
| `moon check --deny-warn` | 任何 warning 即失败 | 不用 `@deprecated` API；不用未使用变量/导入；适配器固定版本 |
| `moon fmt` 后 `git diff --exit-code` | 格式零差异 | 提交前 `moon fmt`；CI 已覆盖 |
| `moon test --target all` + `--release` | 四目标全跑 | 核心四目标必须可编译；适配器隔离 |
| 沙箱当前无 moon 工具链 | 本次无法本地复跑 | 所有结论标注证据来源；M0 第一件事是工具链实测 |

---

## 2. 调研方法与证据

### 2.1 方法

1. 用 mooncakes 官方搜索 API 做关键词枚举（可复现）：

```bash
curl -s "https://mooncakes.io/api/v0/search?kw=wav"
# kw 依次取：wav pcm mp3 flac ogg vorbis opus aiff aac m4a alac audio resample mdct dsp codec
#            vorbis-encoder ogg-encoder aiff encoder m4a
```

2. 对每个候选，读取其 **README 原文**（`raw.githubusercontent.com/<repo>/HEAD/README.md`）与 **CI 配置**（`.github/workflows/ci.yml`）核实：
   - 支持的编译目标（是否有 `--target all` / 显式 target 循环）；
   - 是否零 FFI、是否依赖 C 库；
   - 许可证；
   - 验证方式（是否与参考实现逐样本/相关系数对拍）；
   - 已知限制（README 的「限制 / Limitations / 明确不做」段落）。
3. Registry 元数据（版本、许可证、下载量、创建时间、是否 yanked）来自搜索 API 返回值，采集时间 **2026-12-19**。

### 2.2 证据等级（本文用词约定）

| 用词 | 含义 |
|---|---|
| **已核实** | 本次实际抓到 README/CI 原文，且原文明确写了该结论 |
| **README 声明** | 作者在 README 中声明，但本次未复跑（沙箱无 moon 工具链） |
| **未声明** | README/CI 未提及，按「未知」处理，不假设可用 |
| **推断** | 基于代码结构/依赖关系的判断，需 M0 实测确认 |

> 重要：本次**没有**在任何环境复跑这些包的测试。所有「可用」结论都是「有实现 + 有验证证据 + 许可证可接受」，不等于「已在我们的 CI 矩阵验证」。M0 必须补一次真实 `moon test --target <t>` 的冒烟。

### 2.3 成熟度分级（用于第 3 节卡片）

| 级别 | 判据（本次采用） |
|---|---|
| A | ≥2 个独立验证手段（参考实现对拍 + 自身单测/CI 多目标），README 明确限制 |
| B | 有单测 + 至少一个参考实现对拍，CI 覆盖 ≥2 目标 |
| C | 有单测，但无参考实现对拍，或仅单目标 CI |
| D | 描述与实现不符、boilerplate、或信息不足 |

---

## 3. 生态核实：逐格式

> 下载量为 mooncakes 累计下载（2026-12-19 抓取），只能作为「有没有人用」的弱信号，不能当质量证明。整个音频生态普遍处于 v0.x、单维护者、近 6 个月内创建的状态。

### 3.1 WAV（读写）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 结论 |
|---|---|---|---|---|---|---|
| `Ridge-Lab/moonwavkit` | 0.2.0 | MIT | wasm / wasm-gc / js / native（CI `--target all`） | 398 | **A** | 可直接用 |
| `bw448/moon-wav` | 0.3.0 | Apache-2.0 | 未声明（`preferred_target = "wasm"`，README 只写 `moon build`） | 68 | C | 备选 |
| `Sakuraqwq1/moonaudio` | 0.3.2 | Apache-2.0 | wasm / wasm-gc / native（README 明示，**无 js**） | 84 | B | 备选（还带 AIFF/FLAC） |
| `moonbitstack/moonaudio` | 0.1.1 | Apache-2.0 | 未声明（依赖 4 个 moonbitstack 包） | 125 | C | 仅 PCM16，能力弱 |

**已核实：`MoonWavKit`**
- README 明示「默认 `wasm-gc`；CI 在 Ubuntu 上检查、构建、测试 `wasm`、`wasm-gc`、`js`、`native`」，CI 文件里确实是 `moon check/build/test --target all`。
- 解码输出统一为归一化 `FloatBuffer`；支持 8/16/24/32-bit PCM 与 IEEE float；有流式 64 KiB 分块 API；普通模式单文件上限 16 MiB；CLI 成功退出 0、失败退出 1 并输出错误码。
- 明确不做：不支持 `target_channels` 自动下混（只接受 0 或与源相同）；不依赖宿主音频 API。
- **结论：纯 MoonBit 可行，A 级。**

**已核实：`bw448/moon-wav`**
- 纯 MoonBit，支持 8/16/24/32-bit PCM 解码与编码，float 只解不编；内部统一 `Array[Int]`（32-bit signed）；重采样是线性插值（非带限）。
- 已知限制：不支持 RF64/BWF、无 metadata、多声道仅解码。
- 目标矩阵未声明。
- **结论：可用但能力边界窄，不作为主选。**

**结论（WAV）**：生态有可用包，**但本方案选择自研**（理由见 0.2、6.5）：需要 24-bit/32-float 精确往返、四目标一致、可嵌入 `--deny-warn`/零依赖/无 16 MiB 限制的确定性行为。

---

### 3.2 MP3（解码 / 编码）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 方向 |
|---|---|---|---|---|---|---|
| `enanandesu/mp3` | 0.1.0 | Apache-2.0（内含 minimp3 CC0） | native / wasm / wasm-gc / js | 65 | **A** | 解码 |
| `Sakuraqwq1/moonmp3-encoder` | 0.3.4 | Apache-2.0 | wasm-gc / native（**无 wasm、无 js**） | 128 | **A** | 编码 |

**已核实：`enanandesu/mp3`**
- README：「纯 MoonBit 的 MP3（MPEG-1/2/2.5 Layer III）解码库……解码核心没有第三方运行时依赖」，支持 **native、wasm、wasm-gc、js 四个后端**。
- API：整文件 `decode_all` + 同步增量 `Decoder`（`push` / `next_frame` / `finish_input`），输出交织 `Float`（f32）PCM，保持原始采样率。
- 验证：4 后端回归、异常语料、差分矩阵、与 minimp3/FFmpeg 的对照；仓库带 `tools/test_browser_decode.mjs`（Node 浏览器路径）。
- 许可：Apache-2.0；`third_party/minimp3/LICENSE`（CC0）保留；测试向量来自 minimp3 `vectors/`，有 SHA-256 清单。
- **结论：纯 MoonBit 可行，四目标，A 级。**

**已核实：`Sakuraqwq1/moonmp3-encoder`**
- MPEG-1 Layer III，纯 MoonBit、零 FFI，同一份代码编译到 **wasm-gc 与 native**。
- 覆盖 3 采样率（32/44.1/48 kHz）× 14 档 CBR（32–320 kbps）× 单/双声道 = 84 组配置，逐组编码 + 独立解码校验通过。
- 有长/短块切换、15 张 big_values Huffman 表、`global_gain` 搜索、`main_data_begin` 位保留区。
- **明确不做**：MP3 解码、MPEG-2/2.5 半采样率（8–24 kHz）、VBR、联合立体声、心理声学掩蔽模型。
- 质量边界（作者自述）：无掩蔽模型，位分配是固定 SNR 判据；正弦探针 SNR 27.57–32.61 dB；满幅输入保留约 1 dB 防削顶余量。
- **结论：纯 MoonBit 可行，但目标只有 wasm-gc/native，且只能 CBR。A 级但适用范围受限。**

---

### 3.3 OGG / Vorbis（解码 / 编码）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 方向 |
|---|---|---|---|---|---|---|
| `LL728/moonvorbis` | 0.1.11 | Apache-2.0 | wasm-gc / js（CI 实测） | 1288 | **A** | 解码 |
| `mizchi/audio` | 0.1.2 | Apache-2.0 | 未声明（零依赖） | 3851 | **D** | 自称 encoder，实为 boilerplate |
| `WangYF0829/moonmux` | 0.10.1 | Apache-2.0 | native | 472 | B | 容器 remux，不做 Vorbis 编码 |

**已核实：`LL728/moonvorbis`**
- 纯 MoonBit，不链接 libvorbis/libogg；容器解析、Huffman/VQ、floor 0/1、residue 0/1/2、耦合、IMDCT + OLA 全部自实现。
- 验证证据强：69 单测 + 35 组自造素材「相关系数 1.000000」+ 6 个真实文件「相关系数 ≥0.9987」，并公开了一篇记录 7 处规范偏差的复盘文。
- 目标：`moon test --target wasm-gc`（92 用例）与 `--target js`；默认 `wasm-gc`。**未声明 wasm（legacy）/native。**
- 限制：只做解码，不做编码；CLI 依赖 `moonbitlang/x/fs`，库本身不依赖。
- **结论：纯 MoonBit 可行（解码），A 级，目标受限。**

**已核实：`mizchi/audio`**
- mooncakes 描述是 “audio encoder for wav/ogg”，但 README 原文写 **“WIP audio library” / “Status: Boilerplate only”**，API 里有 `decode_wav`/`decode_ogg`，没有可用的 Ogg/Vorbis 编码入口。
- **结论：不可用。描述与实现不符，D 级。**

**编码侧结论**：用 `vorbis` / `ogg-encoder` / `encoder` 三组关键词枚举后，**mooncakes 上没有任何 Ogg/Vorbis 编码器**。`moonmux` 只做容器读写/重封装（Ogg、WAV、Opus-in-MP4），不含 Vorbis 编码。
**OGG/Vorbis 写 = 纯 MoonBit 不可行（生态缺口）。**

---

### 3.4 FLAC（解码 / 编码）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 方向 |
|---|---|---|---|---|---|---|
| `0717lee/moonflac` | 0.3.4 | Apache-2.0 | native / js / wasm-gc（CI 三目标循环） | 114 | **A** | 解码 + 编码 + Ogg FLAC 封装 |
| `Xcsa-ee/moonflac` | 0.3.5 | Apache-2.0 | wasm-gc / js（CI），native 仅 `check` | 186 | **A** | 解码 |
| `CXREN/flac` | 0.1.0 | Apache-2.0 | wasm（`preferred_target = "wasm"`） | 53 | B | 解码 |
| `Sakuraqwq1/moonflac-encoder` | 0.7.0 | Apache-2.0 | wasm-gc / native | 204 | **A** | 编码 |

**已核实：`0717lee/moonflac`**
- 「pure MoonBit lossless FLAC codec for native, JavaScript and WebAssembly GC」，覆盖解码、原生 FLAC 编码、Ogg FLAC mux、流式、精确裁剪、CLI、浏览器 playground。
- 不使用 libFLAC/FFmpeg/FFI，libFLAC 仅作为外部验证 oracle；CI 对 `native js wasm-gc` 三目标跑 `check/test/build` 与 examples。
- **结论：编解码都可行，三目标，A 级；本方案选它作为 FLAC 适配器首选。**

**已核实：`Xcsa-ee/moonflac`**
- 零 FFI，`wasm-gc`/`js` 三后端（CI 验证 wasm-gc 与 js；native 只过 check），拒绝把 C 封装（如 `moon_rodio`）算作纯实现。
- 有 88 文件三方对拍、6 组变异验证入 CI；支持增量输入与 SEEKTABLE。
- README 还交叉记录了生态：`CXREN/flac`（解码，无 seek/增量说明）、`Sakuraqwq1/moonflac-encoder`（编码）、`0717lee/moonflac`（编解码）。
- **结论：解码可行，A 级；作为备选。**

**已核实：`Sakuraqwq1/moonflac-encoder`**
- 纯 MoonBit、零 FFI 的原生 FLAC 写入，wasm-gc + native；有 LPC/固定预测、Rice 分区、立体声去相关。
- 实测性能自述：16-bit 单声道锯齿波 **213,159 samples/s**（约 44.1 kHz 的 4.83 倍实时）。
- 已知限制：libsndfile 上游 FLAC 路径只支持 8/16/24-bit，非整字节位深与 32-bit 属「未实现格式」。
- **结论：编码可行，但无 js；作为 `0717lee` 的备选。**

**结论（FLAC）**：**读写都可行**，且是纯 MoonBit 里成熟度最高的一类。

---

### 3.5 AIFF / AIFC（读写）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 方向 |
|---|---|---|---|---|---|---|
| `Sakuraqwq1/moonaudio` | 0.3.2 | Apache-2.0 | wasm / wasm-gc / native（**无 js**） | 84 | **B** | AIFF/AIFC 读写 + WAV/AU/FLAC 解码 |
| `OrisGo/mbaudio` | 0.0.2 | Apache-2.0 | wasm-first 门面（依赖 6 个包） | 41 | C | AIFF 只是转发 `moonaudio` |

**已核实：`Sakuraqwq1/moonaudio` 的 `docs/format-support.md`**
- AIFF `FORM/AIFF` ✅（大端 PCM）；AIFC `NONE/twos/sowt/raw /fl32/fl64` ✅；80-bit extended 采样率 ✅（8000/11025/22050/44100/48000/96000 精确）；8/16/24/32-bit PCM ✅；float32/64 ✅（AIFC 写 `FVER`）。
- 明确拒绝：ima4 / MAC3 / MAC6 / GSM / ADPCM，非字节对齐样本位深。
- 该库整体「零依赖，只依赖 `moonbitlang/core`」，wasm / wasm-gc / native 同码；CI 有 wasm-gc 与 native 构建。
- **结论：纯 MoonBit 可行，但缺 js 目标；B 级。**

**本方案取舍**：AIFF 读写自研（与 WAV 共用 chunk/大端工具），保证四目标；`moonaudio` 作为交叉验证 oracle，不进默认依赖。

---

### 3.6 AAC / M4A / MP4（读写）

| 包 | 版本 | 许可证 | 目标 | 下载 | 成熟度 | 说明 |
|---|---|---|---|---|---|---|
| `milkbobo/ffmpeg-moonbit` | 0.5.0 | **LGPL-2.1-or-later** | **wasm**（README 全部命令 `--target wasm`） | 142 | **A**（功能）/ 风险高（许可） | FFmpeg 9.0.x 的纯 MoonBit 移植，含 AAC-LC 编解码 + MP4/CAF/ADTS/LOAS 封装 |
| `OrisGo/mbaudio` | 0.0.2 | Apache-2.0 | wasm-first | 41 | C | 门面；`full` 包才挂 FFmpeg 后端 |
| `Milky2018/moon_rodio`（仓库 `moonbit-community/moon_rodio`） | 0.3.8 | Apache-2.0 | **native only** | 6846 | B | 播放库；解码走 C FFI（`dr_libs` 等），不可进浏览器 |
| `WangYF0829/moonmux` | 0.10.1 | Apache-2.0 | native | 472 | B | 只有 Opus-in-MP4 单轨，**明确不含 AAC/ALAC 转码** |

**已核实：`milkbobo/ffmpeg-moonbit`**
- README：「用 MoonBit 移植 FFmpeg 9.0.3 的常用媒体处理功能，面向 WebAssembly」，需要 **MoonBit 1.0+**；SIMD 依赖 `moonbitlang/core/simd` 并声明 `allow-experimental-packages`。
- AAC 能力（README 原文要点）：
  - 解码：裸 ADTS、MPEG-TS、WAV、Wave64、IEC 61937 支持 AAC-LC 与 HE-AAC v1/v2；MP4/CAF/Matroska 支持 AAC-LC；LOAS/LATM 支持 AAC-LC。
  - 编码：**AAC-LC 编码**，可导出 MP4、CAF、Matroska、FLV、ADTS、LOAS、MPEG-TS。
  - 命令示例：`moon run --target wasm cmd/decode-audio -- input.wav --format mp4_aac --output track.m4a`。
- 许可与合规（README 原文）：「H.264、HEVC、AAC 等编解码标准在一些司法辖区可能受专利池（如 Via LA）约束」；**精简版 npm WASM 明确不含 AAC**，完整版仅源码、本地构建。
- **结论：技术上「纯 MoonBit 可行」，但仅 wasm 目标、LGPL-2.1-or-later、AAC 专利风险、包体与构建成本高。**

**已核实：`moon_rodio`**
- README：「native-only MoonBit audio playback library」，`preferred_target = "native"`，依赖 `moon_cpal`；`moon.mod` 里还挂了 `--moonbit-unstable-prebuild`。
- 第三方交叉证据：`Xcsa-ee/moonflac` README 指出 `moon_rodio` 的 FLAC 路径是 `decoder/flac_vorbis_native.c` 里的 `DR_FLAC_IMPLEMENTATION` C FFI。
- **结论：不能作为 wasm 侧方案。**

**结论（AAC/M4A）**：默认 **不做**，列为 Tier 3 opt-in。若产品确实需要 AAC，唯一路径是 `ffmpeg-moonbit` 的完整本地构建（wasm），并接受 LGPL + 专利评估。

---

### 3.7 相关能力（非目标格式，但方案会用到）

| 包 | 版本 | 许可证 | 目标 | 用途 | 结论 |
|---|---|---|---|---|---|
| `Ag108/MoonSRC` | 0.3.0 | Apache-2.0 | native / js / wasm-gc | 多相 Blackman-sinc 流式重采样，8k–192k，1–8 声道 | 可用的对照 oracle；核心仍自研 |
| `LL728/moonopus` | 0.2.2 | Apache-2.0 | wasm-gc / js / native | Ogg Opus 解码 | **仅 CELT-only、单声道、config 28–31**；SILK/hybrid 未实现 |
| `cp15695540483/moontag` | 0.2.1 | Apache-2.0 | 未声明 | ID3v2 / Vorbis Comment / APEv2 / MP4 ilst | 可选，M4 再做 |
| `WangYF0829/moonmux` | 0.10.1 | Apache-2.0 | native | Ogg/WAV/Opus-in-MP4 容器读写 | 仅容器参考，不引入 |

> 注意：`moonopus` 虽然下载量高（1216），但 README 明确「当前可解码范围：CELT-only 且全频带（config 28–31）、单声道；范围外显式返回错误」。这是**部分实现**，不能当作「Opus 支持」。

---

### 3.8 逐格式结论总表

| 格式 | 读 | 写 | 纯 MoonBit 结论 | 主要原因 |
|---|---|---|---|---|
| CodeAudio（SVG metadata） | ✅ | ✅ | **可行（自研）** | 格式本身简单，工作量在 MDCT/q9/噪声拟合 |
| WAV（PCM 8/16/24/32、float） | ✅ | ✅ | **可行（自研）** | 确定性强、无专利 |
| AIFF / AIFC | ✅ | ✅ | **可行（自研）** | 与 WAV 同构，仅大端/80-bit 采样率 |
| MP3 | ✅（`enanandesu/mp3`） | ✅（`Sakuraqwq1/moonmp3-encoder`） | **可行** | 编码仅 wasm-gc/native、仅 CBR |
| FLAC | ✅ | ✅ | **可行** | 生态最成熟 |
| OGG/Vorbis | ✅（`LL728/moonvorbis`） | ❌ | **读可行，写不可行** | 无任何编码器实现 |
| Ogg Opus | ⚠️ 部分 | ❌ | **不可行（完整）** | 仅 CELT 单声道子集；无编码 |
| AAC-LC | ⚠️ 仅 FFmpeg 移植 | ⚠️ 仅 FFmpeg 移植 | **默认不做** | LGPL + 专利 + 仅 wasm |
| M4A / MP4 音频容器 | ⚠️ 仅 FFmpeg 移植 | ⚠️ 仅 FFmpeg 移植 | **默认不做** | 同上 |
| ALAC | ⚠️ 仅 FFmpeg 移植 | ⚠️ 仅 FFmpeg 移植 | **默认不做** | 同上 |

---

## 4. 分层支持矩阵

### 4.1 分层定义

- **Tier 1 — 现在就能做**：零第三方依赖、纯 MoonBit、四目标（wasm / wasm-gc / js / native）全部编过、可进主 CI 门禁。
- **Tier 2 — 依赖生态包**：功能成立，但编译目标或功能范围受上游包限制；必须隔离 CI，锁定版本。
- **Tier 3 — FFI / 无实现 / 许可不可接受**：默认不构建，仅保留设计接口与评估结论。

### 4.2 矩阵

| 格式 | 读/写 | Tier | 依赖（版本） | 编译目标 | 风险 | 备注 |
|---|---|---|---|---|---|---|
| CodeAudio SVG | 读 | **T1** | 无 | wasm / wasm-gc / js / native | 中 | 兼容性逆实现，需金标夹具 |
| CodeAudio SVG | 写 | **T1** | 无 | 同上 | 中高 | 必须被官方 JS 解码器接受 |
| WAV PCM（8/16/24/32） | 读 | **T1** | 无（自研） | 同上 | 低 | 不支持 ADPCM/μ-law |
| WAV PCM（8/16/24/32） | 写 | **T1** | 无（自研） | 同上 | 低 | 默认 16-bit，可选 24/32 |
| WAV float32/64 | 读 | **T1** | 无（自研） | 同上 | 低 | 用于与 JS 逐样本对照 |
| WAV float32 | 写 | **T1** | 无（自研） | 同上 | 低 | 审计/对照用 |
| AIFF / AIFC | 读 | **T1** | 无（自研） | 同上 | 低 | 大端 + 80-bit extended |
| AIFF / AIFC | 写 | **T1** | 无（自研） | 同上 | 低 | AIFC float 写 `FVER` |
| PCM 重采样（带限） | — | **T1** | 无（自研） | 同上 | 中 | 48/44.1→16k，抗混叠 |
| MP3 解码 | 读 | **T2** | `enanandesu/mp3@0.1.0` | native / wasm / wasm-gc / js | 中 | v0.1.0，API 可能变 |
| MP3 编码 | 写 | **T2** | `Sakuraqwq1/moonmp3-encoder@0.3.4` | **wasm-gc / native** | 中高 | 无 wasm/js；仅 CBR；无心理声学模型 |
| FLAC 解码 | 读 | **T2** | `0717lee/moonflac@0.3.4` | native / js / wasm-gc | 中 | 备选 `Xcsa-ee/moonflac@0.3.5`、`CXREN/flac@0.1.0` |
| FLAC 编码 | 写 | **T2** | `0717lee/moonflac@0.3.4` 或 `Sakuraqwq1/moonflac-encoder@0.7.0` | native / js / wasm-gc（后者无 js） | 中 | 位深 4–32 支持程度需实测 |
| Ogg Vorbis 解码 | 读 | **T2** | `LL728/moonvorbis@0.1.11` | **wasm-gc / js** | 中 | 无 wasm/native 声明 |
| Ogg Vorbis 编码 | 写 | **T3** | **无实现** | — | 高 | 生态缺口，自研成本极高 |
| Ogg Opus 解码 | 读 | **T3** | `LL728/moonopus@0.2.2` | wasm-gc / js / native | 高 | 仅 CELT 单声道全频带 |
| Opus 编码 | 写 | **T3** | 无实现 | — | 高 | — |
| AAC-LC 解码 | 读 | **T3** | `milkbobo/ffmpeg-moonbit@0.5.0` | **wasm** | 高 | LGPL-2.1-or-later + 专利提示 + MoonBit 1.0+ |
| AAC-LC 编码 | 写 | **T3** | 同上 | **wasm** | 高 | 同上 |
| M4A / MP4（音频轨） | 读/写 | **T3** | 同上（`mp4_aac`） | **wasm** | 高 | 仅单/双声道 AAC-LC |
| ALAC | 读/写 | **T3** | `mbaudio/full` → ffmpeg 后端 | **wasm** | 高 | 门面依赖 6 包 |
| WAV + ADPCM / μ-law / MP3-in-WAV | 读 | **T3** | 无 | — | — | 明确拒绝，返回 `UnsupportedFormat` |
| 播放 / 设备输出 | — | **T3** | `moon_rodio` / `moon_cpal` | native only | 高 | C FFI，不在本方案范围 |

### 4.3 纯 MoonBit 下「明确做不到」的清单与原因

| 能力 | 结论 | 原因（具体，不含糊） |
|---|---|---|
| Ogg Vorbis **编码** | 做不到 | mooncakes/GitHub 上无实现。Vorbis 编码需要码本训练（MST/率失真）、psychoacoustic 模型、floor/residue 打包，工作量远超本项目；且无参考编码器可对拍。 |
| AAC-LC 编解码（不引入 LGPL） | 做不到 | 唯一实现是 FFmpeg 的 MoonBit 移植，LGPL-2.1-or-later；另有 AAC 专利池风险；且仅 wasm 目标。 |
| M4A/MP4 音频容器（无 FFmpeg） | 做不到 | 生态无独立 MP4 muxer；`moonmux` 只做 Opus-in-MP4 单轨且仅 native。 |
| Opus 完整解码/编码 | 做不到 | `moonopus` 仅 CELT-only 单声道；SILK/hybrid 与编码器均无。 |
| ALAC | 做不到（独立实现） | 仅 FFmpeg 移植路径。 |
| 24-bit 大端 AIFF（用生态包） | 可做但无 js | `moonaudio` 支持 AIFF 读写，但不声明 js 目标；如果要四目标，必须自研。 |

> 说明：以上「做不到」都指**纯 MoonBit + 可接受许可证**。若允许 FFI，native 侧可通过 `moon_rodio`/`miniaudio` 绑定覆盖 MP3/FLAC/Vorbis/MP4A，但那样就失去 wasm/js 与「零 C 依赖」的核心价值，本方案不采纳。

---

## 5. CodeAudio 格式模型（逆向规格）

> 本节把已知信息固化成可实现、可测试的规格。**标 ⚠️ 的条目是未定点**，必须用官方 JS 解码器产出的金标夹具锁定（见 Q1–Q10）。

### 5.1 profile 解析

示例：`mdct-r16000-h512-q9-legacybg`

建议模型（token 由 `-` 分隔，顺序无关，未知 token 报错而不是忽略）：

| token | 含义 | 取值约束 |
|---|---|---|
| `mdct` | 变换族标识 | 必须为 `mdct`，否则 `UnsupportedProfile` |
| `r<rate>` | 采样率 Hz | 8000–48000，且 `rate` 能被 2 整除 |
| `h<hop>` | hop（样本数） | 2 的幂，`128 ≤ hop ≤ 4096`；`hop/16 ≥ 1` |
| `q<levels>` | 量化级数 | 必须为 9（当前唯一已知），否则报错 |
| `legacybg` | 噪声填充模式 | 固定种子 xorshift 背景噪声 |

派生参数：

| 符号 | 公式 | 示例（hop=512, rate=16000） |
|---|---|---|
| `N` | `N = hop` | 512 |
| 窗长 `L` | `L = 2N` | 1024 |
| 帧数 `F` | `F = ceil(samples / N)` ⚠️ 以元数据 `samples`/`duration` 为准 | 70400 → 138（含尾帧） |
| 段数 `S` | `S = ceil(F / 16)` | 138 → 9 |
| bin 数 | `N`（`k = 0 … N-1`） | 512 |
| bin→Hz | `f(k) = (k + 0.5) · rate / (2N)` ⚠️ 取整规则待锁定 | 15.625 Hz/bin |
| 频带边界→bin | `b(edge) = edge · 2N / rate` ⚠️ floor/round 待锁定 | 150 Hz → 9.6 |

11 个频带的 12 个边界：`0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, rate/2`。`rate=16000` 时最后一个边界为 8000 Hz。

> 注意：`hop=512` 时 `rate/2` 对应 bin 512（越界一格），说明 bin 与 Hz 的映射是 `k · 15.625` 还是 `(k+0.5) · 15.625` 会改变 band 归属。**必须用夹具锁定，不能靠猜。**

### 5.2 元数据结构（IR）

已知语义（来自 qwen-svg 调研）：

```
<cosine>                        ← 系数容器
  ├─ 每 16 帧一段（segment）    ← 段上有 gainDb
  │    └─ 每帧一行（row）       ← 行上有 gainOffsetDb
  │         └─ bins="start:q,q,…"  ← 起始 bin : 最多 16 个连续有符号系数
  └─ …
噪声包络：11 个频带，knots 线性插值
```

规范化 IR（与具体属性名解耦，便于 schema 适配）：

```
StreamMeta {
  profile      : Profile
  sample_rate  : Int
  hop          : Int
  samples      : Int          // 总样本数（尾帧裁剪依据）
  segments     : Array[Segment]
  noise        : NoiseModel   // 11 频带 + 插值方式
}

Segment {
  index        : Int          // 覆盖帧 [index*16, index*16+16)
  gain_db      : Double       // 段增益
  rows         : Array<Row>   // 恰好 16 行（末段可少）
}

Row {
  frame        : Int
  gain_offset_db : Double     // 行偏移（相对段增益）
  runs         : Array<Run>
}

Run {
  start        : Int          // [0, hop)
  coeffs       : Array[Int]   // 长度 1..16，值域 [-9, 9]（0 表示该 bin 显式置零）
}
```

⚠️ 需要夹具确认的点：
- `gainDb` 与 `gainOffsetDb` 是**相加**还是**覆盖**（本方案默认相加：`g = gainDb + gainOffsetDb`）；
- `bins` 是 `start:q,q,…` 还是 `start:len:q,…`；
- 元数据里是否显式存 `samples`（否则只能由 `duration × rate` 推导，会引入取整误差）；
- `run` 是否允许 `q = 0`（若不允许，零系数只能靠缺省 + 噪声填充）。

### 5.3 解码数学（PCM 重建）

对每个段 `s`、每行 `r`：

1. 总增益：`g = gainDb[s] + gainOffsetDb[r]`，`A = 10^(g/20)`。
2. 去量化：
   `â[k] = sign(q) · A · (|q| / 9)²`，其中 `sign(0) = 0`。
3. 未出现的 bin：保留 `â[k] = NaN/占位`，进入噪声填充。
4. 噪声填充（`legacybg`）：
   - `x ← xorshift32(x)`，种子 `73421`；
   - 用 `x` 映射到 `u ∈ [-1, 1]` ⚠️（映射方式待锁定）；
   - 频带包络 `E(band(k))` 由 11 个 knots 线性插值到 bin；
   - `â[k] = u · E(band(k)) · A` ⚠️（是否再乘 `A` 待锁定）。
5. IMDCT + 窗 + 重叠相加（正弦窗，`w[n] = sin(π(n+0.5)/L)`）：

```
y[n] = (2/N) · Σ_{k=0}^{N-1} â[k] · cos( (π/N) · (n + 0.5 + N/2) · (k + 0.5) )
out[f·N + n - N/2] += w[n] · y[n]        // Float32 累加
```

> 索引会到 `-N/2`：实现时在输出缓冲前预留 `N/2` 个零样本，最后整体右移丢弃，
> 或等价地把写入偏移记为 `f·N + n`、输出从 `N/2` 开始取。两种写法必须与 JS 完全一致。

6. 尾帧裁剪到 `samples`。
7. 峰值处理：`peak = max|out|`；若 `peak > 1`，整体乘 `1/peak` ⚠️（也可能是硬 clip，需夹具确认）。
8. 输出 `Pcm { sample_rate, channels: 1, samples: f32 }`。

> 关于缩放：`(2/N)` 是标准 MDCT 完美重建常量。如果官方 JS 解码器内部用的是别的常量（例如未归一化），**解码端必须逐行照抄 JS，不做「数学上更正确」的改写**。编码端的分析缩放则用「解码端缩放 × 往返标定系数 α」补齐，α 由 M0 的金标测量得出（见 9.2）。

### 5.4 编码数学（PCM → 系数）

给定 16 kHz 单声道 `x[n]`：

1. 分帧：`z = [0]*(N/2) ++ x ++ [0]*(N/2 + F·N)`，取 `frame_f = z[f·N … f·N+2N)`。
2. 分析 MDCT：
   `X[f][k] = Σ_{n=0}^{2N-1} w[n] · frame_f[n] · cos( (π/N)(n + 0.5 + N/2)(k + 0.5) )`。
3. 段/行增益（见 9.3）。
4. q9 量化（见 9.5）：`q = clamp(round(9·sqrt(|X|/A)), 0, 9)`。
5. run 选择（见 9.4）。
6. 频带噪声估计（见 9.6）。
7. 序列化为 SVG 片段（见 9.7）。

### 5.5 边界与校验规则（解码器必须严格执行）

| 规则 | 违反时的错误 |
|---|---|
| `profile` 首 token 必须是 `mdct` | `UnsupportedProfile` |
| `hop` 必须是 2 的幂且 `128 ≤ hop ≤ 4096` | `InvalidHop(hop)` |
| `rate` 必须 8000–48000 且为偶数 | `InvalidSampleRate(rate)` |
| `q` 必须是 9 | `UnsupportedQuantizer(q)` |
| `start` 必须 `0 ≤ start < hop` | `BinOutOfRange(start)` |
| `coeffs.length` 必须 `1 ≤ len ≤ 16` | `RunTooLong(len)` |
| `start + len ≤ hop` | `RunOutOfBounds(start, len)` |
| run 不得跨越 `hop/16`、`hop/4`、`hop/2`、`hop` 边界 | `RunCrossesBoundary(start, len)` |
| `|q| ≤ 9` | `InvalidQuantCode(q)` |
| 段内行数 `≤ 16`，总帧数 `= ceil(samples/hop)` | `FrameCountMismatch` |
| 元数据总字节数上限（DoS） | `MetadataTooLarge(bytes)` |

> 这些规则同时是**负例测试清单**（见 10.2）。

---

## 6. 架构设计

### 6.1 PCM 中间层（唯一内部表示）

```
Pcm {
  sample_rate : Int        // Hz，> 0
  channels    : Int        // 1 = mono, 2 = stereo；暂不支持 >2
  samples     : Array[Float]  // 交错（interleaved），长度 = frames × channels
}                          // 标称满刻度 ±1.0（Float = f32）
```

**决策与理由**

| 决策 | 选择 | 理由 |
|---|---|---|
| 样本类型 | **f32（MoonBit `Float`）** | 与官方 JS 解码器的 `Float32Array` 对齐；MDCT/q9/增益拟合都在浮点域；i16 会在中间步骤引入不可逆量化 |
| 布局 | **交错** | 与 WebAudio `AudioBuffer` 的多声道语义、MP3/FLAC 解码器输出、「PCM 流」直觉一致；交错换 planar 只在需要时做 |
| 归一化 | **±1.0 满刻度** | 跨格式统一；整数格式在边界一次性转换 |
| 声道 | **1/2** | CodeAudio 本身单声道；立体声只用于输入下混；>2 明确拒绝（`UnsupportedChannels`） |
| 不可变/可变 | `Array[Float]`，库函数**不原地修改入参** | 便于测试与并行；性能敏感路径提供显式 `*_into` 变体 |

**边界转换规则**

| 源格式 | → Pcm | 规则 |
|---|---|---|
| PCM u8 | `(v - 128) / 128` | 直流偏置 128 |
| PCM i16 | `v / 32768` | 用 32768，不是 32767（避免 +1 溢出） |
| PCM i24 | `v / 8388608` | 符号扩展后归一化 |
| PCM i32 | `v / 2147483648` | 同上 |
| float32/64 | 原样（超界不 clamp，交给容错策略） | 保留审计能力 |
| Pcm → i16 | `round(clamp(x, -1, 1-1/32768) · 32768)` | 四舍五入用 round-half-away-from-zero，确定性 |

### 6.2 解码路径

```
SVG 文本
  └─(1) 定位 <metadata>…</metadata>，剥离 CDATA
      └─(2) 最小 XML 解析 → 元素/属性树
          └─(3) schema 适配 → StreamMeta（IR）
              └─(4) 校验（5.5 全部规则）
                  └─(5) 系数矩阵（F × N，f32）
                      ├─(6a) 去量化 â = sign(q)·A·(|q|/9)²
                      └─(6b) legacybg 噪声填充（xorshift32, seed 73421）
                          └─(7) IMDCT + 正弦窗 + 重叠相加（f32 累加）
                              └─(8) 尾帧裁剪 + peak 限幅
                                  └─(9) Pcm(16 kHz, mono)
                                      ├─→ WAV 写出
                                      ├─→ 原始 f32 导出（给 JS 对拍）
                                      └─→ 统计/诊断报告
```

### 6.3 编码路径

```
源文件（WAV/AIFF/MP3/FLAC/…）
  └─(1) 容器嗅探 + 解码 → Pcm（原始采样率）
      └─(2) 下混为单声道（(L+R)/2）
          └─(3) 带限重采样 → 16 kHz
              └─(4) 分帧 + 正弦窗 + 前向 MDCT（N=512, L=1024, 50% 重叠）
                  └─(5) 段增益（16 帧/段）+ 行偏移（每帧）
                      └─(6) q9 量化 + run 选择（≤16 连续 bin、不跨 4 个粗边界）
                          └─(7) 频带噪声包络拟合（11 带）
                              └─(8) 序列化 <cosine>/bins/gainDb/gainOffsetDb
                                  └─(9) 注入 SVG（保留其余节点不变）
                                      └─(10) 自检：本仓解码器复读 → SNR/峰值
```

### 6.4 包结构（建议）

```
moon-sine/
├── moon.mod                     # 根模块：零第三方依赖（M1/M2 阶段）
├── moon.pkg                     # 门面包：只做 re-export / 版本常量
├── audio/
│   ├── pcm/                     # Pcm、采样格式转换、下混、峰值、限幅
│   ├── dsp/                     # 窗函数、MDCT/IMDCT、余弦表、f32 舍入工具
│   ├── resample/                # 多相 FIR（Kaiser 窗 sinc）+ 质量档
│   ├── container/
│   │   ├── wav/                 # RIFF 读写（PCM 8/16/24/32、float32/64）
│   │   └── aiff/                # FORM/AIFF/AIFC 读写（大端、80-bit rate）
│   ├── sniff/                   # magic bytes → Format（wav/aiff/mp3/flac/ogg/svg）
│   └── codeaudio/
│       ├── profile/             # profile 字符串解析与派生参数
│       ├── model/               # StreamMeta / Segment / Row / Run / NoiseModel
│       ├── xml/                 # 最小 XML 扫描、解析、序列化
│       ├── quant/               # q9 量化律、增益、频带插值
│       ├── noise/               # xorshift32 + 噪声合成
│       ├── decode/              # 系数 → PCM
│       └── encode/              # PCM → 系数 → 元数据
├── cmd/main/                    # CLI（native 优先，wasm 走 base64/stdin）
└── docs/codeaudio-design.md     # 本文档

adapters/                        # 独立 moon 模块（自带 moon.mod，不进主 CI）
├── moon.mod                     # 依赖：mp3 / moonflac / moonvorbis
├── mp3/                         # → Pcm
├── flac/                        # → Pcm
└── vorbis/                      # → Pcm
```

包边界原则：

1. `audio/codeaudio/*` **不得** import `container/*` 或 `resample/*`——编解码核心只认 `Pcm` 与 IR，方便单独测试与在浏览器里只带解码器。
2. `container/*` 不得 import `codeaudio/*`。
3. `cmd/main` 只做参数解析、IO、错误码映射，不含算法。
4. 适配器模块只依赖上游包 + `audio/pcm`，不反向污染核心。

### 6.5 依赖策略与 CI 隔离

**核心（根模块）零依赖的理由**

1. `moon test --target all` 会构建模块内**所有**包（按 moon 当前行为，M0 复核）。只要引入一个不支持 legacy `wasm` 的包，主 CI 立刻红。生态里大量包只覆盖 `wasm-gc/js/native`（`moonvorbis`、`moonmp3-encoder`、`moonflac-encoder`、`ffmpeg-moonbit` 都是如此）。
2. `moon check --deny-warn` 会把上游包的 warning 也算进来（同模块编译），固定版本也无法保证未来不引入 warning。
3. 零依赖能让 `moon run cmd/main --target wasm` 的产物体积保持可控（这对「SVG 里带音频」的使用场景是硬指标）。

**适配器隔离方案**

- `adapters/` 下放**独立 `moon.mod`**（例如 `allenli178/moon-sine-adapters`），有自己的 `moon.pkg` 与 `supported_targets` 声明。
- 根模块不 import 它，`moon test --target all` 不会碰它。
- 适配器 CI 单独一条 workflow，按包的真实能力选 target（例如 MP3 适配器跑四目标，Vorbis 适配器只跑 wasm-gc/js）。
- 发布时作为可选模块，用户按需 `moon add`。

> 待确认（Q11）：`moon.pkg` 的 `supported_targets` 是「元数据」还是会影响 `--target all` 的构建选择。文档原文只说“This is package metadata, not a conditional compilation rule”。M0 用真实工具链验证后，再决定适配器是「独立模块」还是「同模块 + supported_targets」。

### 6.6 编译目标策略

| 目标 | 核心 | 适配器 | 说明 |
|---|---|---|---|
| `wasm`（legacy，默认） | ✅ 必须 | 视上游 | 主 CI 必过；不要用 GC-only 特性 |
| `wasm-gc` | ✅ 必须 | 多数可用 | 浏览器演示首选 |
| `js` | ✅ 必须 | 部分可用 | Node 测试方便 |
| `native` | ✅ 必须 | 多数可用 | CLI 主目标（文件 IO 最稳） |

**编码规范（为了四目标一致）**

- 只用 `moonbitlang/core`；不用 `moonbitlang/x`（核心内）。
- 浮点：内部计算用 `Double`，但**每一个 JS 侧 `Float32Array` 存储点**都必须显式转 `Float`，并对齐运算顺序（见 9.8）。
- 整数溢出：避免隐式环绕，`Int` 运算前做范围检查（尤其是 `f*hop + n` 的索引）。
- 不使用 `@ffi`、`extern`、平台特化文件。

---

## 7. 公开 API（.mbti 契约）

> 下面是**接口意图**。具体字段可见性（`pub(all)` vs 访问器）与 derive 由 MoonBit 版本决定，最终以 `moon info` 生成的 `.mbti` 为准；`.mbti` 一旦发布，按语义化版本承诺不破坏。

### 7.1 核心类型

```moonbit
///|
pub enum SampleFormat {
  U8
  I16
  I24
  I32
  F32
  F64
}

///|
/// 内部唯一 PCM 表示：交错、f32、标称满刻度 ±1.0。
pub struct Pcm {
  // 字段可见性由 moon 版本决定；外部优先用访问器
  sample_rate : Int
  channels : Int
  samples : Array[Float]
}

///|
pub fn Pcm::new(
  sample_rate : Int,
  channels : Int,
  samples : Array[Float],
) -> Result[Pcm, AudioError]

///|
pub fn Pcm::frames(self : Pcm) -> Int

///|
pub fn Pcm::duration_ms(self : Pcm) -> Double

///|
pub fn Pcm::peak(self : Pcm) -> Float
```

### 7.2 错误类型

```moonbit
///|
pub suberror AudioError {
  UnsupportedFormat(String)          // 容器/编码不认识
  TruncatedInput(Int, Int)           // (offset, need)
  InvalidHeader(String)
  UnsupportedChannels(Int)
  UnsupportedSampleRate(Int)
  EmptyInput
}

///|
pub suberror CodeAudioError {
  MetadataNotFound
  MetadataTooLarge(Int)              // 字节数
  MalformedMetadata(String)          // XML/属性层
  UnsupportedProfile(String)
  UnsupportedQuantizer(Int)
  InvalidHop(Int)
  InvalidSampleRate(Int)
  MissingField(String)
  BinOutOfRange(Int)
  RunTooLong(Int)
  RunOutOfBounds(Int, Int)           // (start, len)
  RunCrossesBoundary(Int, Int)       // (start, len)
  InvalidQuantCode(Int)
  FrameCountMismatch(Int, Int)       // (expected, actual)
  SampleCountMismatch(Int, Int)
  SelfCheckFailed(String)            // 编码后自检失败
}

///|
// 说明：下文签名统一写 Result[T, CodeAudioError]；
// 是否引入类型别名以编译器的 typealias 支持为准，不强求。
```

### 7.3 诊断与报告

```moonbit
///|
pub enum Severity {
  Info
  Warning
}

///|
pub struct Diagnostic {
  code : String        // 稳定机器码，如 "W_RUN_MERGED"
  severity : Severity
  message : String     // 人类可读
}

///|
pub struct StreamInfo {
  profile : String
  sample_rate : Int
  hop : Int
  frames : Int
  segments : Int
  samples : Int
  explicit_coefficients : Int
  noise_bins : Int
  band_edges_hz : Array[Int]
}

///|
pub struct DecodeReport {
  info : StreamInfo
  peak_before_limit : Float
  limited : Bool
  warnings : Array[Diagnostic]
}

///|
pub struct DecodedAudio {
  pcm : Pcm
  report : DecodeReport
}
```

### 7.4 解码 / 编码入口

```moonbit
///|
pub struct DecodeOptions {
  // 默认：strict=true, limit=true, max_metadata_bytes=8 MiB
  strict : Bool
  apply_peak_limit : Bool
  max_metadata_bytes : Int
}

///|
pub fn DecodeOptions::default() -> DecodeOptions

///|
/// 从完整 SVG 文本解码。
pub fn decode_svg(svg : String, options? : DecodeOptions) -> CodeAudioResult[DecodedAudio]

///|
/// 从已剥离的 metadata 内容解码（测试/嵌入场景）。
pub fn decode_metadata(
  metadata : String,
  options? : DecodeOptions,
) -> CodeAudioResult[DecodedAudio]

///|
/// 只解析头部，不做 IMDCT。
pub fn probe_svg(svg : String) -> CodeAudioResult[StreamInfo]

///|
pub enum NoiseMode {
  LegacyBg
  None
}

///|
pub struct EncodeOptions {
  sample_rate : Int            // 默认 16000
  hop : Int                    // 默认 512
  q_levels : Int               // 默认 9
  noise : NoiseMode            // 默认 LegacyBg
  max_run : Int                // 默认 16
  max_coefficients_per_frame : Int // 默认 96
  gain_step_db : Double        // 默认 0.1
  apply_peak_limit : Bool      // 默认 true
}

///|
pub fn EncodeOptions::default() -> EncodeOptions

///|
/// PCM → metadata 片段（不含外层 SVG）。
pub fn encode_metadata(pcm : Pcm, options? : EncodeOptions) -> CodeAudioResult[String]

///|
/// PCM → 完整 SVG（基于模板注入；不复制模板以外的视觉内容）。
pub fn encode_svg(
  pcm : Pcm,
  template : String,
  options? : EncodeOptions,
) -> CodeAudioResult[String]

///|
/// 把 metadata 片段注入到已有 SVG 的 <metadata> 内，保留其余节点。
pub fn inject_metadata(svg : String, payload : String) -> CodeAudioResult[String]
```

### 7.5 容器与重采样

```moonbit
///|
pub struct WavDecodeOptions {
  target_channels : Int        // 0 = 保持；1/2 = 显式下混
  clamp : Bool                 // 默认 true
}

///|
pub fn wav_decode(bytes : Bytes, options? : WavDecodeOptions) -> Result[Pcm, AudioError]

///|
pub struct WavEncodeOptions {
  format : SampleFormat        // 默认 I16
  dither : Bool                // 默认 false（确定性优先）
}

///|
pub fn wav_encode(pcm : Pcm, options? : WavEncodeOptions) -> Result[Bytes, AudioError]

///|
pub fn aiff_decode(bytes : Bytes) -> Result[Pcm, AudioError]

///|
pub fn aiff_encode(pcm : Pcm, format? : SampleFormat) -> Result[Bytes, AudioError]

///|
pub enum ResampleQuality {
  LowLatency
  Balanced
  HighQuality
}

///|
pub struct ResampleOptions {
  quality : ResampleQuality
  channels : Int               // 1/2
}

///|
pub fn resample(
  pcm : Pcm,
  target_rate : Int,
  options? : ResampleOptions,
) -> Result[Pcm, AudioError]
```

### 7.6 格式嗅探与适配器接口

```moonbit
///|
pub enum AudioFormat {
  Wav
  Aiff
  Mp3
  Flac
  OggVorbis
  CodeAudioSvg
  Unknown
}

///|
pub fn sniff(bytes : Bytes) -> AudioFormat

///|
/// 适配器统一签名（放在 adapters 模块，核心不依赖）。
pub fn decode_to_pcm(bytes : Bytes) -> Result[Pcm, AdapterError]
```

### 7.7 API 稳定性承诺

- `audio/codeaudio/*`、`audio/pcm`、`audio/container/*` 的公开符号一旦进入发布版本，按语义化版本管理。
- 新增字段用带默认值的 options 结构，不破坏既有调用。
- 错误变体只增不改；已有变体的语义不变。
- **不做**「为了兼容旧 API 而保留未使用参数」的 shim（团队规范：直接改）。

---

## 8. CLI 设计

### 8.1 命令树

```
moon-sine audio decode   <input.svg> [-o output.wav] [--format wav|f32] [--json] [--strict]
moon-sine audio encode   <input>     [-o output.svg] [--template tpl.svg] [--rate 16000] [--hop 512]
                                     [--q 9] [--max-coeff 96] [--json]
moon-sine audio probe    <input.svg> [--json]
moon-sine audio convert  <input>     <output> [--json]
moon-sine audio info     <input>     [--json]
```

### 8.2 行为约定

| 约定 | 规则 |
|---|---|
| 默认输出路径 | `decode`：`<input>.wav`；`encode`：`<input>.svg`（不覆盖输入） |
| `--format f32` | 输出裸交错 f32 小端，供与 JS oracle 逐样本比对（不写 WAV 头） |
| `--json` | stdout 只输出一个 JSON 对象（诊断也进 JSON），便于 CI 断言 |
| 人类输出 | 默认 stderr 打摘要，stdout 只打结果路径或数据 |
| 覆盖保护 | 输出已存在时默认拒绝；`--force` 才覆盖 |
| 输入 `-` | 从 stdin 读，按 `--format` 解码（SVG 文本 or base64） |
| 输出 `-` | 写 stdout（二进制），日志必须走 stderr |
| `--strict` | 把 Warning 升级为失败（`W_*` → 退出 6） |

### 8.3 退出码（固定契约）

| 码 | 名称 | 触发条件 |
|---|---|---|
| `0` | OK | 成功（有 Warning 但非 strict 也算成功） |
| `2` | USAGE | 参数缺失/未知/互斥冲突 |
| `3` | NO_INPUT | 输入不存在/不可读 |
| `4` | BAD_INPUT | 容器或元数据格式错误（`MalformedMetadata`、`TruncatedInput`、`InvalidHeader`） |
| `5` | UNSUPPORTED | 格式/编码/profile/目标不支持（`UnsupportedFormat`、`UnsupportedProfile`、`UnsupportedQuantizer`、`UnsupportedChannels`） |
| `6` | DECODE_FAILED | 语义校验失败（越界、run 越界、帧数不符等）或 strict 下的 Warning |
| `7` | ENCODE_FAILED | 编码失败或自检 SNR/峰值不达标 |
| `8` | WRITE_FAILED | 输出写失败/已存在未加 `--force` |
| `9` | INTERNAL | 不变量被破坏（bug；必须带 `--json` 的 `panic_id`） |

> 退出码是**对外契约**，脚本化调用依赖它；新增错误必须映射到上表，不允许随手新增码。

### 8.4 文件 IO 与编译目标

- CLI 主目标：**native**（`moon run cmd/main --target native`），文件读写最稳定。
- `wasm` / `wasm-gc` / `js` 下 `cmd/main` 仍必须**编译通过**（否则 `moon test --target all` 红）。做法：
  - 文件 IO 放在 `cmd/main/io_native.mbt`，用 `moon.pkg` 的 `targets` 只对支持的目标启用；
  - 其余目标提供 `io_stdio.mbt`：从 stdin 读 base64/文本，向 stdout 写 base64；
  - `main` 只依赖一个 `io` 抽象接口。
- 这条必须在 M1 就落地，不能等 CI 红了再补。

### 8.5 示例

```bash
# 解码到 WAV（native）
moon run cmd/main --target native -- audio decode cover.svg -o cover.wav --json

# 导出裸 f32，与官方 JS 解码结果逐样本比对
moon run cmd/main --target native -- audio decode cover.svg --format f32 -o cover.f32

# 从 WAV 编码（44.1k 立体声 → 16k 单声道）
moon run cmd/main --target native -- audio encode voice.wav -o voice.svg --template empty.svg --json

# 只读头部
moon run cmd/main --target native -- audio probe cover.svg --json
```

---

## 9. 编码器要点

### 9.1 重采样到 16 kHz

- 目标：44.1/48 kHz → 16 kHz 单声道，**必须抗混叠**（否则 8 kHz 以上折叠进 0–8 kHz，MDCT 会把它们编码成噪声，听感明显）。
- 方案：多相 FIR，Kaiser 窗 sinc，默认 `Balanced`：每相 64 taps、β=8.6、截止 `0.45 × min(fs_in, fs_out)`，过渡带留 10%。
- 边界：两端零延拓；输出帧数 `ceil(N_in × fs_out / fs_in)`；同速率直通（bit-exact copy）。
- 质量档：
  - `LowLatency`：32 taps/相，用于预览；
  - `Balanced`：64 taps/相，默认；
  - `HighQuality`：128 taps/相，用于离线母版。
- 验证：扫频 `20 Hz → 0.49·fs_out`，混叠抑制 ≥ 60 dB（Balanced）；与 `Ag108/MoonSRC` 的输出做相关性对照（不作为依赖，只作 oracle）。

### 9.2 MDCT 分析

| 参数 | 值 | 说明 |
|---|---|---|
| 窗长 `L` | `2·hop = 1024` | 50% 重叠，TDAC |
| 帧移 `hop` | 512（32 ms） | 与 profile 一致 |
| 窗 | 正弦：`w[n] = sin(π(n+0.5)/L)` | 与官方解码器一致；不要换 Hann/KBD |
| 输出 bin | `N = hop` | `k = 0 … N-1` |
| 变换 | MDCT-IV：`Σ w[n]·x[n]·cos((π/N)(n+0.5+N/2)(k+0.5))` | 标准形式 |
| 缩放 | `α`（标定常量） | 解码端用官方 JS 的缩放；分析端乘 `α` 使往返重建 SNR 最大 |

**实现建议**

- 预计算余弦矩阵 `hop × 2hop`（512×1024 = 524,288 个 f32 ≈ 2 MiB）。native/wasm 均可接受；若 wasm 体积敏感，改用 FFT 实现（M4）。
- 前向/反向共用同一张矩阵（转置 + 窗），避免两套数值路径不一致。
- 自检：对白噪声做 `MDCT → IMDCT → OLA`，要求 SNR ≥ 90 dB。如果达不到，先修缩放/窗，不要继续调量化。

### 9.3 段增益与行偏移估计

目标：让每个 16 帧段的系数幅度落在 q9 的有效动态范围内（`|q|=9` 对应 `A = 10^(g/20)`），同时尽量少用「余量」。

```
for each segment (16 frames):
  peak_seg = max |X[f][k]| over frames in segment, all k
  gain_db  = ceil_to_step(20·log10(peak_seg + ε), 0.1)   // 向上取整，避免溢出
  for each row f in segment:
    peak_row = max |X[f][k]|
    offset   = min(0, ceil_to_step(20·log10(peak_row/peak_seg + ε), 0.1))
    A_f      = 10^((gain_db + offset)/20)
```

- `ε = 1e-9` 防 `log(0)`。
- 增益量化步长 0.1 dB，输出用定点小数（如 `-3.2`），**不要输出科学计数法**（官方 JS 解析器可能只认普通小数，见 9.7）。
- 若某段全零（静音），`gain_db` 取 0 或 `-90`，行偏移 0，所有 `q=0`，噪声包络为 0。**必须避免 NaN**。

### 9.4 位分配与 run 选择

约束（来自格式）：

- 每个 run 最多 16 个连续 bin；
- run 不得跨 `hop/16`、`hop/4`、`hop/2`、`hop` 四个粗边界（512 时即 32 / 128 / 256 / 512）；
- 每个 run 只有一个 `start` + 系数序列，**run 数越少越省**。

算法（贪心 + 预算，先保证可播，再谈质量）：

```
budget = max_coefficients_per_frame          // 默认 96
for each row:
  q[k] = clamp(round(9·sqrt(|X[k]|/A_f)), 0, 9)
  cand[k] = (q[k] != 0) and (|X[k]| >= band_floor(k))   // band_floor 由频带噪声底估计
  // 1) 按 |X| 从大到小排序候选
  // 2) 依次接纳，若接纳后能把已有 run 合并/延长（≤16 且不跨边界）则优先
  // 3) 超出 budget 或 run 数超限（默认 8）则停止
  // 4) 剩余候选丢弃 → 交给噪声填充
  // 5) 每个 run 内若出现 q=0 的空洞，允许显式写 0（保持连续），或拆成两个 run 取更省者
```

取舍：

- 低频（<1 kHz）优先保留（人耳敏感、能量集中）；
- 高频（>6 kHz）更多依赖噪声包络，省位数；
- 静音帧允许 0 个 run（编码开销最小）。

### 9.5 q9 量化与误差预算

量化律：`â = sign(q)·A·(|q|/9)²`，`q ∈ {-9…9}`。

反解（编码器用）：

```
q = clamp( round( 9 · sqrt(|c| / A) ), 0, 9 )
```

误差分析（用于设定验收阈值）：

- 相邻码字间距：`dâ/dq = 2Aq/81`，代入 `q = 9√(a/A)` 得 `Δ ≈ 2a/9`；
- 即**相对步长约 22%**，均匀量化误差功率 `≈ (Δ/2)²/3`；
- 单系数理论 SNR `≈ 10·log10(3 / (1/9)²) ≈ 23.9 dB`；
- 因此**整段 SNR 验收线定在 20 dB**（含噪声填充与频带裁剪的损失），目标 24 dB。

> 结论要提前对齐：这是「能用、体积小、能被官方播放器播」的编码，不是音乐分发级编码。不要用 MP3/AAC 的听感标准要求它。

### 9.6 频带噪声估计

- 11 个频带（12 个边界 knots）在 **bin 域**线性插值成一条包络曲线 `E(k)`。
- 对每段（或每帧，取决于 5.2 的 Q8）：
  1. 计算未被显式编码的残差 `r[k] = X[k] - X̂[k]`；
  2. 按频带求 `r` 的 RMS；
  3. 把 RMS 转成与 `A_f` 同尺度的值，量化到 0.1 dB 或 3 位有效数字；
  4. 写入 11 个 knots。
- 关键：**噪声能量必须与解码端 PRNG 的方差匹配**。解码端 `u ∈ [-1,1]` 的方差是 `1/3`，所以包络值应存 `sqrt(3)·RMS`（或等价标定），否则噪声会系统性偏小/偏大 —— 这个标定同样要靠 M0 夹具确认（Q4）。
- 全零残差 → 包络写最小值（如 `-90` 或 `0`），不要写 NaN。

### 9.7 如何保证官方 JS 解码器能正确播放

编码器输出要满足「官方解析器的隐式契约」，逐条检查：

| # | 检查 | 失败症状 |
|---|---|---|
| 1 | `profile` token 顺序/拼写与官方一致 | 官方直接拒绝或走错路径 |
| 2 | 数字用普通十进制（`-3.2`、`0.5`），无 `1e-3`、无 `+` 号 | `parseFloat` 行为差异 |
| 3 | `bins` 分隔符、冒号、逗号与官方一致（无空格） | 解析成 `NaN` |
| 4 | 每个 run 的 `start` 在 `[0, hop)`，长度 ≤16，不跨 4 个粗边界 | 越界/断言 |
| 5 | `|q| ≤ 9` 且为整数 | 反量化越界 |
| 6 | 段内行数 ≤16，总行数 = `ceil(samples/hop)` | 长度不匹配 |
| 7 | `samples` 与实际帧数、`hop` 自洽 | 尾部多/少样本、爆音 |
| 8 | 噪声 knots 数量 = 11（或 12 个边界） | 插值越界 |
| 9 | 元数据在 `<metadata><![CDATA[…]]></metadata>` 内，且 `]]>` 不出现在内容中 | CDATA 提前结束 |
| 10 | UTF-8、无 BOM、换行 `\n` | 解析器对 BOM 敏感 |

实现上提供 `--strict` 自检：编码完成后**用本仓解码器复读**，逐项比对 `StreamInfo`，任何不一致 → 退出 7。

### 9.8 这是兼容性逆实现：验证方式

**原则：不重新发明，逐行移植。**

1. **参考实现优先**：以官方播放页内嵌的 JS 解码器为唯一规范。MoonBit 解码器按 JS 源码逐行翻译（包括循环顺序、变量复用、`Float32Array` 的写入点），不按「数学等价」重写。
2. **Float32 水位线**：JS 里凡是写进 `Float32Array` 的地方，MoonBit 侧必须显式 `-> Float`；凡是 `Math.` 调用，MoonBit 侧用 `Double` 并保持同样顺序。禁止把 `a*b + c` 改写成 `a.mul_add(b, c)`。
3. **金标夹具**（M0 产出）：
   - 3 个真实 SVG（不同 profile/hop/内容密度）；
   - 官方 JS 解码后的裸 f32 PCM（小端）；
   - 每个夹具的 `StreamInfo`（帧数、段数、系数个数、峰值）。
4. **三级对拍**：

| 级别 | 输入 | 比较对象 | 通过标准 |
|---|---|---|---|
| L1 | 官方 SVG | JS PCM vs 本仓 PCM | 相对误差 ≤ 1e-6，或 i16 输出逐样本完全一致 |
| L2 | 本仓编码 SVG | 本仓解码 vs 源 PCM | SNR ≥ 20 dB，峰值 ≤ 1.0 |
| L3 | 本仓编码 SVG | **官方 JS 解码** vs 源 PCM | 与 L2 的 SNR 差 ≤ 1 dB；且能正常播放（无异常/静音） |

> L3 是真正的验收门槛：只通过 L2 说明「自己和自己一致」，不代表格式正确。`moonvorbis` 的复盘文（52 个测试全绿却解不出正弦波）就是这个坑的实例。

5. **浏览器执行方式**：`tools/js_oracle.mjs` 用 Playwright/Chromium 打开本地播放页，`AudioBuffer.getChannelData()` 取 PCM，base64 回传落盘。Node 侧只做文件搬运与比对，不在 Node 里跑 WebAudio。

---

## 10. 测试计划

### 10.1 测试层次

| 层 | 位置 | 是否进主 CI | 说明 |
|---|---|---|---|
| 单元测试 | 各包 `*_wbtest.mbt` | ✅ | 位读取、xorshift、量化律、run 校验、WAV chunk |
| 黑盒测试 | `*_test.mbt` | ✅ | 公开 API 行为、错误变体 |
| 快照测试 | `debug_inspect` | ✅ | IR 序列化、诊断输出（结构化、稳定） |
| 金标对拍 | `tools/` + 脚本 | ⚠️ 单独 job | 需要 JS/浏览器，不塞进 `moon test` |
| 性能基线 | `tools/bench` | ⚠️ 单独 job | 阈值断言，避免 CI 抖动误报 |
| 模糊测试 | `tools/fuzz` | 可选 | 元数据随机变异，验证「不 panic」 |

### 10.2 用例清单

**A. 金标解码（L1）**

| ID | 输入 | 期望 |
|---|---|---|
| D-01 | fixture A（hop=512，4.4 s） | 帧数 138、段数 9；PCM 与 JS 相对误差 ≤1e-6 |
| D-02 | fixture B（不同 hop） | 派生参数正确；越界 run 被拒 |
| D-03 | fixture C（密集 bin） | 系数计数与 `StreamInfo` 一致；无噪声 bin |
| D-04 | 同 fixture 解码两次 | 字节完全一致（确定性） |

**B. 往返（L2/L3）**

| ID | 输入 | 期望 |
|---|---|---|
| R-01 | 440 Hz 正弦，3 s | SNR ≥ 24 dB |
| R-02 | 20 Hz–7.9 kHz 扫频 | 最差频点 SNR ≥ 18 dB，无混叠尖峰 |
| R-03 | 语音（16 kHz 单声道） | SNR ≥ 20 dB，无爆音 |
| R-04 | 静音 | 全 0，无 NaN，峰值 0 |
| R-05 | 满幅方波 | 峰值 ≤1.0，无溢出 |
| R-06 | 44.1 kHz 立体声 → 编码 | 下混/重采样后 SNR ≥ 20 dB（L3 同样） |

**C. 负例（必须返回指定错误，不得 panic）**

| ID | 构造 | 期望错误 |
|---|---|---|
| N-01 | 无 `<metadata>` | `MetadataNotFound` |
| N-02 | `<![CDATA[` 未闭合 | `MalformedMetadata` |
| N-03 | `profile` 缺 `mdct` | `UnsupportedProfile` |
| N-04 | `hop=500`（非 2 的幂） | `InvalidHop(500)` |
| N-05 | `hop=8192` | `InvalidHop(8192)` |
| N-06 | `q8` | `UnsupportedQuantizer(8)` |
| N-07 | `start = 512`（=hop） | `BinOutOfRange(512)` |
| N-08 | run 长度 17 | `RunTooLong(17)` |
| N-09 | `start=30, len=4`（跨 32 边界） | `RunCrossesBoundary(30, 4)` |
| N-10 | `q=10` | `InvalidQuantCode(10)` |
| N-11 | 帧数与 `samples/hop` 不符 | `FrameCountMismatch` |
| N-12 | 元数据 9 MiB | `MetadataTooLarge` |
| N-13 | 截断的 WAV `data` | `TruncatedInput` |
| N-14 | WAV 声明 3 声道 | `UnsupportedChannels(3)` |
| N-15 | AIFF `SSND` offset 越界 | `InvalidHeader` |
| N-16 | 随机字节当 SVG | `MetadataNotFound` 或 `MalformedMetadata`（不得 panic） |
| N-17 | `gainDb = NaN` | `MalformedMetadata` |

**D. 性能（见 10.3）**

**E. 跨目标**

| ID | 命令 | 期望 |
|---|---|---|
| T-01 | `moon check --deny-warn` | 0 warning |
| T-02 | `moon fmt && git diff --exit-code` | 无差异 |
| T-03 | `moon test --target all` | 全绿 |
| T-04 | `moon test --target all --release` | 全绿 |
| T-05 | `moon build --target wasm --release` | 产物体积记录（基线） |

### 10.3 性能基线

**测量对象**：hop=512、138 帧、最坏情况「密集 bin」（每帧 512 个非零系数，无噪声填充）。

| 指标 | native（release） | wasm（release） | 说明 |
|---|---|---|---|
| 解码 4.4 s | ≤ 300 ms | ≤ 1.5 s | 朴素 O(N²) IMDCT |
| 编码 4.4 s | ≤ 800 ms | ≤ 3 s | 含重采样 + 分析 + 量化 |
| 峰值内存 | ≤ 32 MiB | ≤ 64 MiB | 余弦矩阵 2 MiB + 系数矩阵 |
| i16 WAV 写出 | ≤ 50 ms | ≤ 200 ms | 纯拷贝 |

- 公式：每帧 IMDCT `2N × N = 524,288` 次乘加；138 帧 ≈ 72.4M 次。native 约 0.05–0.1 s，wasm 约 0.3–0.6 s，上面阈值留了 3 倍余量。
- 优化（M4）：FFT-MDCT 把 O(N²) 降到 O(N log N)，预计 5–10 倍；矩阵按需生成以省 2 MiB。
- 基线要落在仓库里（`docs/perf-baseline.md` 或 CI artifact），每次改动对比，**不允许静默劣化 > 20%**。

### 10.4 CI 集成

- 主 CI（现有 `stable_check.yml`）**不改**：`moon test --target all` 只跑根模块。
- 新增可选 job：
  - `js-oracle`：拉取官方播放器 + Playwright，跑 L1/L3；
  - `perf`：只在 `main` 分支跑，产出基线 artifact；
  - `adapters`：独立模块，按包的真实目标矩阵跑。
- 对拍脚本失败要输出**可复现的最小输入**（fixture 路径 + 首个差异样本索引 + 两侧数值），不能只打印「mismatch」。

---

## 11. 里程碑与验收标准

> 不写工期，只写顺序、依赖与验收。每个里程碑结束时仓库必须处于「四条门禁全绿」状态。

### M0 — 规格锁定与金标夹具（不改业务代码）

**产出**

- `docs/codeaudio-spec.md`：把第 5 节所有 ⚠️ 项填成确定值（Q1–Q10 关闭）；
- `fixtures/`：3 个真实 SVG + 官方 JS 解码出的裸 f32 PCM + `StreamInfo` JSON；
- 工具链验证记录：`moon version --all`、四目标 `moon check/test` 各一次；
- 依赖目标矩阵实测表（对第 3 节每个候选包跑一遍 `moon build --target <t>`）。

**验收**

- [ ] profile 字段表 100% 有确定值，无 ⚠️；
- [ ] 3 个夹具的 JS PCM 与本仓「参考移植版」相对误差 ≤1e-6；
- [ ] 每个候选包的目标支持结论从「README 声明」升级为「实测」；
- [ ] 确认 `supported_targets` 对 `--target all` 的真实行为（Q11）。

### M1 — 解码到 WAV（Tier 1）

**范围**：`audio/pcm`、`audio/dsp`、`audio/codeaudio/{profile,model,xml,quant,noise,decode}`、`audio/container/wav`（写）、CLI `decode` / `probe`。

**验收**

- [ ] D-01…D-04 全过；i16 WAV 与 JS 逐样本一致；
- [ ] N-01…N-12、N-16、N-17 全过（错误码精确匹配）；
- [ ] T-01…T-05 全绿；
- [ ] 4.4 s 解码 native ≤ 300 ms、wasm ≤ 1.5 s；
- [ ] `moon run cmd/main --target wasm` 能编译（IO 分流落地）。

### M2 — 从 WAV 编码（Tier 1）

**范围**：`audio/resample`、`audio/codeaudio/encode`、CLI `encode` / `convert`。

**验收**

- [ ] R-01…R-06 达标（SNR ≥ 20 dB，正弦 ≥ 24 dB）；
- [ ] **官方 JS 解码器能播放本仓生成的 SVG**（L3 通过，且 SNR 与 L2 差 ≤1 dB）；
- [ ] 生成文件的 `probe` 结果与编码参数一致；
- [ ] 同输入两次编码字节完全一致；
- [ ] 44.1/48 kHz 立体声输入可用，混叠抑制 ≥60 dB；
- [ ] 编码自检失败时退出码 7，不产出半成品。

### M3 — 重采样完善与更多格式（Tier 1 + Tier 2）

**范围**：WAV 全位深/float、AIFF 读写、`audio/sniff`、`adapters/` 独立模块（MP3 读、FLAC 读、Vorbis 读）。

**验收**

- [ ] 格式矩阵（第 4.2 节 Tier 1/2）逐项有用例，不支持项返回 `UnsupportedFormat`；
- [ ] 适配器独立 CI 按真实目标矩阵跑通，主 CI 不受影响；
- [ ] 24-bit / float WAV 往返 1 LSB；
- [ ] AIFF 与 `moonaudio` 的输出做交叉对拍（作为 oracle，不作为依赖）；
- [ ] 任一适配器缺失时，CLI 给出「未启用该格式」的可诊断错误，不 panic。

### M4 — 可选优化（不阻塞发布）

- FFT-MDCT（性能 5–10×）；
- 流式解码（`push`/`next_frame`）；
- 浏览器 demo（wasm-gc + 官方 JS 播放器对照页）；
- MP3/FLAC 写（Tier 2 适配器）；
- AAC/M4A 评估报告（只出结论，不默认集成）。

**验收**：每项独立开关；默认构建行为不变；性能与体积不劣化。

---

## 12. 风险与待确认问题

### 12.1 风险

| ID | 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|---|
| R1 | **格式无公开规范**，只有实现；字段名/顺序/取整随时可能变 | 高 | 高 | 金标夹具 + profile 版本化 + 未知 token 直接拒绝（fail-closed）；不做「猜测性兼容」 |
| R2 | **浮点一致性**：JS 的 f64 运算 + `Float32Array` 存储与 MoonBit 路径不一致 | 高 | 高 | 逐行移植；显式 f32 水位线；L1 用裸 f32 比对，不用 i16 掩盖误差 |
| R3 | **IMDCT 缩放常量未知** | 高 | 高 | M0 标定 α；先做 PR 自检（≥90 dB）再对拍 |
| R4 | **PRNG 消耗顺序/分布未知** | 高 | 中高 | 夹具反推；把 `NoiseGen` 做成可替换策略，方便切换 |
| R5 | **peak 限幅语义未知**（归一化 vs 硬 clip） | 中 | 中 | 夹具测峰值；两种都实现，按实测选 |
| R6 | 第三方包 v0.x、单维护者、API 可能变 | 高 | 中 | 精确版本锁定（moon 无锁文件）；必要时 fork/vendor；适配器隔离 |
| R7 | `--target all` 与依赖目标矩阵冲突 | 中高 | 高 | 核心零依赖；适配器独立 moon 模块；M0 实测 `supported_targets` |
| R8 | LGPL / AAC 专利 | 中 | 高 | AAC 一律 Tier 3、opt-in、默认不构建；出法务评估再谈 |
| R9 | 性能不达标（朴素 O(N²)） | 中 | 中 | 阈值 + 基线；M4 FFT-MDCT 兜底 |
| R10 | wasm 下文件 IO 不可用 | 中 | 中 | `targets` 分文件；stdin/stdout base64 约定；CLI 主目标 native |
| R11 | 编码质量被误解为「音乐级」 | 中 | 中 | 在文档/CLI 输出明确 SNR 与用途（语音/提示音/低码率封面音频） |
| R12 | 当前沙箱无 moon，所有结论未实测 | 高 | 中 | M0 第一件事装工具链并跑四目标冒烟；结论全部标注证据等级 |

### 12.2 待确认问题（需要 qwen-svg / 样例方回答）

| ID | 问题 | 为什么必须问 | 默认假设（若无法确认） |
|---|---|---|---|
| Q1 | `<metadata>` 内元素的**完整 schema**（根元素名、属性名、命名空间） | 决定 XML 适配层 | 按 5.2 的 IR 做宽松映射，字段名可配置 |
| Q2 | 是否显式存**总样本数**；尾帧如何裁剪 | 决定输出长度与最后一个 hop | 存 `samples`；缺失则 `duration×rate` 并记 Warning |
| Q3 | bin→Hz 映射与 band 边界取整（`floor`/`round`） | 决定频带归属与噪声包络 | `f(k)=(k+0.5)·rate/(2N)`，边界 `round` |
| Q4 | xorshift32 的**状态更新式、取值映射、每帧消耗顺序**、是否乘 `A` | 噪声逐样本一致 | 每 bin 一次、`u=x/2^32*2-1`、再乘包络 |
| Q5 | IMDCT 的**归一化常量**（是否 `2/N`） | 决定幅度与 α | 按 `2/N`，M0 标定 |
| Q6 | peak 限幅是**整体归一化**还是**硬 clip** | 决定满幅行为 | 整体归一化到 ≤1 |
| Q7 | `gainDb` 与 `gainOffsetDb` 是**相加**还是覆盖 | 决定去量化幅度 | 相加 |
| Q8 | 11 带噪声包络的**存储粒度**（每段 / 每帧） | 决定 IR 与编码拟合 | 每段 11 值 |
| Q9 | run 的 4 个粗边界判定是**严格不跨**还是允许端点 | 决定合法编码空间 | 严格：`floor(start/edge) == floor((start+len-1)/edge)` |
| Q10 | 官方 JS 对**未知属性/多余空白/数字格式**的容忍度 | 决定编码器输出格式 | 只输出已知属性、紧凑十进制 |
| Q11 | `moon.pkg` 的 `supported_targets` 是否影响 `--target all` | 决定适配器隔离方式 | 按「不影响」处理，用独立模块 |

---

## 13. 对现有代码与 CI 的影响

### 13.1 当前状态

- `moon-sine.mbt` 为空注释；`cmd/main/main.mbt` 只 `println("Hello")`；`moon.pkg` 为空。
- 本设计**不要求**现在改任何文件。M1 才会新增包与 CLI 子命令。

### 13.2 四条门禁的兼容性分析

| 门禁 | 影响 | 应对 |
|---|---|---|
| `moon check --deny-warn` | 新增代码若有 unused import/变量、弃用 API 会失败 | 核心不用 deprecated；适配器固定版本；CI 先跑 check |
| `moon fmt` + `git diff --exit-code` | 新增文件未格式化会失败 | 提交前 `moon fmt`；编辑器保存时格式化 |
| `moon test --target all` | 新增包必须四目标可编译；`cmd/main` 的文件 IO 是最大风险 | IO 分文件（`targets`）+ 独立适配器模块 |
| `moon test --target all --release` | 浮点优化可能改变结果 | 测试不用「必须 bit-exact」的脆弱断言（除金标 f32 外）；金标对比放 native/wasm 两目标 |

### 13.3 依赖与版本策略

- moon 没有锁文件，`moon.mod` 里写**精确版本**（如 `enanandesu/mp3@0.1.0`），不写范围。
- 每个适配器在 README/注释里记录：上游版本、许可证、验证日期、目标矩阵。
- 上游 yanked 或破坏性升级时，优先 fork 到 `adapters/vendor/`，不追最新。

### 13.4 发布形态

- 根模块：`allenli178/moon-sine`（核心，零依赖）。
- 适配器模块：独立发布（如 `allenli178/moon-sine-adapters`），用户按需引入。
- CLI：随根模块发布，默认只带 Tier 1 能力。

---

## 14. 附录

### 14.1 参考链接（按格式）

- WAV
  - [Ridge-Lab/moonwavkit](https://mooncakes.io/docs/Ridge-Lab/moonwavkit) · [GitHub](https://github.com/Ridge-Lab/MoonWavKit)
  - [bw448/moon-wav](https://mooncakes.io/docs/bw448/moon-wav)
  - [Sakuraqwq1/moonaudio](https://mooncakes.io/docs/Sakuraqwq1/moonaudio) · [format-support.md](https://github.com/Sakuraqwq1/moonaudio/blob/main/docs/format-support.md)
- MP3
  - [enanandesu/mp3](https://mooncakes.io/docs/enanandesu/mp3) · [GitHub](https://github.com/enanandesu/mp3.mbt)
  - [Sakuraqwq1/moonmp3-encoder](https://mooncakes.io/docs/Sakuraqwq1/moonmp3-encoder)
- Vorbis / Opus
  - [LL728/moonvorbis](https://mooncakes.io/docs/LL728/moonvorbis) · [项目页](https://ll728.github.io/moonvorbis/)
  - [LL728/moonopus](https://mooncakes.io/docs/LL728/moonopus)
  - [WangYF0829/moonmux](https://mooncakes.io/docs/WangYF0829/moonmux)
- FLAC
  - [0717lee/moonflac](https://mooncakes.io/docs/0717lee/moonflac)
  - [Xcsa-ee/moonflac](https://mooncakes.io/docs/Xcsa-ee/moonflac)
  - [CXREN/flac](https://mooncakes.io/docs/CXREN/flac)
  - [Sakuraqwq1/moonflac-encoder](https://mooncakes.io/docs/Sakuraqwq1/moonflac-encoder)
- AAC / MP4
  - [milkbobo/ffmpeg-moonbit](https://mooncakes.io/docs/milkbobo/ffmpeg-moonbit) · [GitHub](https://github.com/milkbobo/ffmpeg-moonbit)
  - [OrisGo/mbaudio](https://mooncakes.io/docs/OrisGo/mbaudio)
  - [moonbit-community/moon_rodio](https://mooncakes.io/docs/Milky2018/moon_rodio)
- 其他
  - [Ag108/MoonSRC](https://mooncakes.io/docs/Ag108/MoonSRC)（重采样 oracle）
  - [cp15695540483/moontag](https://mooncakes.io/docs/cp15695540483/moontag)（标签，M4 可选）
  - [moonbitlang/x/fs](https://mooncakes.io/docs/moonbitlang/x/fs)（CLI 文件 IO）

### 14.2 术语

| 术语 | 含义 |
|---|---|
| PCM | 脉冲编码调制，本方案指线性量化采样序列 |
| MDCT | 改进离散余弦变换，50% 重叠、TDAC |
| hop | 帧移（样本数），也是 MDCT 输出 bin 数 |
| q9 | 9 级量化码，反量化 `â = sign(q)·A·(|q|/9)²` |
| 段（segment） | 16 个 MDCT 帧的分组，共享 `gainDb` |
| 粗边界 | `hop/16`、`hop/4`、`hop/2`、`hop`，run 不得跨越 |
| 金标夹具 | 用官方 JS 解码器产出的参考 PCM + 元信息，用于逐样本对拍 |
| L1/L2/L3 | 见 9.8 的三级对拍 |

### 14.3 可复现的调研命令

```bash
# 关键词枚举（本次实际执行）
for kw in wav pcm mp3 flac ogg vorbis opus aiff aac m4a alac audio resample mdct dsp codec \
          vorbis-encoder ogg-encoder aiff encoder m4a; do
  echo "=== $kw ==="
  curl -s "https://mooncakes.io/api/v0/search?kw=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$kw")" \
    | python3 -c "import json,sys;[print(m['name'],m['version'],m['license'],m['description'][:80]) for m in json.load(sys.stdin)[:8]]"
done

# 目标矩阵核实（示例）
curl -s https://raw.githubusercontent.com/0717lee/moonflac/HEAD/.github/workflows/ci.yml
curl -s https://raw.githubusercontent.com/Ridge-Lab/MoonWavKit/HEAD/.github/workflows/ci.yml
curl -s https://raw.githubusercontent.com/Sakuraqwq1/moonaudio/HEAD/docs/format-support.md
```

### 14.4 本文档的完成定义（DoD）

- [ ] 第 4.2 节矩阵每一行的「依赖」「目标」「风险」都有出处（本文第 3 节）；
- [ ] 第 5 节所有 ⚠️ 在 M0 关闭；
- [ ] 第 7 节 API 能在 M1 直接落成 `.mbti`；
- [ ] 第 10 节用例可直接转成测试文件；
- [ ] 第 11 节每个里程碑的验收项可被 CI 或脚本自动判定。
