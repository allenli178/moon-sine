// 基准夹具的信号源：确定性、无文件依赖，native / wasm / js 三个目标生成结果一致。
// 波形覆盖静音、单音、扫频、白噪声与满幅方波（设计文档 10.3 的压测场景）。

///|
pub(all) enum Waveform {
  Silence
  Tone
  Sweep
  WhiteNoise
  Square
}

///|
pub fn Waveform::to_string(self : Waveform) -> String {
  match self {
    Silence => "silence"
    Tone => "tone"
    Sweep => "sweep"
    WhiteNoise => "noise"
    Square => "square"
  }
}

///|
pub fn parse_waveform(text : String) -> Waveform? {
  match text {
    "silence" => Some(Silence)
    "tone" => Some(Tone)
    "sweep" => Some(Sweep)
    "noise" => Some(WhiteNoise)
    "square" => Some(Square)
    _ => None
  }
}

///|
pub fn all_waveforms() -> Array[Waveform] {
  [Silence, Tone, Sweep, WhiteNoise, Square]
}

///|
/// 32-bit LCG，常数取自 Numerical Recipes；只用于生成可复现的白噪声。
fn lcg_next(state : UInt32) -> (UInt32, Double) {
  let next = state * 1664525U + 1013904223U
  (next, next.to_double() / 2147483648.0 - 1.0)
}

///|
/// 按 `kind / sample_rate / channels / frames` 生成交错 f32 PCM。
pub fn waveform_pcm(
  kind : Waveform,
  sample_rate : Int32,
  channels : Int32,
  frames : Int32,
) -> @pcm.Pcm {
  let total = frames * channels
  let samples : Array[Float] = Array::make(total, 0.0)
  let rate = sample_rate.to_double()
  let duration = frames.to_double() / rate
  let mut state = 2654435769U
  let mut phase = 0.0
  for frame in 0..<frames {
    let t = frame.to_double() / rate
    let value = match kind {
      Silence => 0.0
      Tone => 0.5 * @math.sin(2.0 * @math.PI * 440.0 * t)
      Sweep => {
        let start = 20.0
        let stop = 0.45 * rate
        let frequency = start * @math.pow(stop / start, t / duration)
        phase = phase + 2.0 * @math.PI * frequency / rate
        0.5 * @math.sin(phase)
      }
      WhiteNoise => {
        let (next, noise) = lcg_next(state)
        state = next
        0.3 * noise
      }
      Square =>
        if @math.sin(2.0 * @math.PI * 220.0 * t) >= 0.0 {
          1.0
        } else {
          -1.0
        }
    }
    for channel in 0..<channels {
      samples[frame * channels + channel] = Float::from_double(value)
    }
  }
  @pcm.Pcm::new(sample_rate, channels, samples) catch {
    _ => abort("bench waveform: invalid PCM parameters")
  }
}
