// 零依赖 PCM 重采样：多相 Kaiser 窗 sinc FIR。
// 默认 Balanced = 每相 64 taps、beta 8.6、截止 0.45 * min(fs_in, fs_out)。
// 两端零延拓，输出帧数 ceil(N_in * fs_out / fs_in)；同速率直通（逐样本复制）。

///|
pub(all) enum ResampleQuality {
  LowLatency
  Balanced
  HighQuality
}

///|
pub(all) struct ResampleOptions {
  quality : ResampleQuality
  channels : Int32
}

///|
pub fn ResampleOptions::default() -> ResampleOptions {
  { quality: ResampleQuality::Balanced, channels: 0, }
}

///|
fn taps_per_phase(quality : ResampleQuality) -> Int32 {
  match quality {
    LowLatency => 32
    Balanced => 64
    HighQuality => 128
  }
}

///|
fn kaiser_beta(quality : ResampleQuality) -> Double {
  match quality {
    LowLatency => 6.0
    Balanced => 8.6
    HighQuality => 12.0
  }
}

///|
fn gcd(a : Int32, b : Int32) -> Int32 {
  let mut x = if a < 0 { -a } else { a }
  let mut y = if b < 0 { -b } else { b }
  while y != 0 {
    let remainder = x % y
    x = y
    y = remainder
  }
  x
}

///|
fn bessel_i0(x : Double) -> Double {
  let half = x / 2.0
  let mut term = 1.0
  let mut sum = 1.0
  for k in 1..<64 {
    let ratio = half / k.to_double()
    term = term * ratio * ratio
    sum = sum + term
    if term <= sum * 1.0e-17 {
      break
    }
  }
  sum
}

///|
fn sinc(x : Double) -> Double {
  if x.abs() < 1.0e-12 {
    1.0
  } else {
    let angle = @math.PI * x
    @math.sin(angle) / angle
  }
}

///|
/// 原型滤波器：长度 taps*u + 1，关于中心对称，DC 增益约等于 u。
fn build_prototype(
  u : Int32,
  taps : Int32,
  beta : Double,
  cutoff : Double,
) -> FixedArray[Double] {
  let center = taps * u / 2
  let length = 2 * center + 1
  let scale = 2.0 * cutoff * u.to_double()
  let denominator = bessel_i0(beta)
  let prototype = FixedArray::make(length, 0.0)
  for n in 0..<length {
    let offset = (n - center).to_double()
    let normalized = offset / center.to_double()
    let window = bessel_i0(beta * (1.0 - normalized * normalized).sqrt()) /
      denominator
    prototype[n] = scale * sinc(2.0 * cutoff * offset) * window
  }
  prototype
}

///|
fn convert_channels(
  pcm : @pcm.Pcm,
  target : Int32,
) -> @pcm.Pcm raise @pcm.AudioError {
  match target {
    0 => pcm
    1 =>
      if pcm.channels == 1 {
        pcm
      } else {
        let mono : Array[Float] = []
        for frame in 0..<pcm.frames() {
          let left = pcm.samples[frame * 2].to_double()
          let right = pcm.samples[frame * 2 + 1].to_double()
          mono.push(Float::from_double((left + right) / 2.0))
        }
        @pcm.Pcm::new(pcm.sample_rate, 1, mono)
      }
    2 =>
      if pcm.channels == 2 {
        pcm
      } else {
        let stereo : Array[Float] = []
        for sample in pcm.samples {
          stereo.push(sample)
          stereo.push(sample)
        }
        @pcm.Pcm::new(pcm.sample_rate, 2, stereo)
      }
    _ => raise @pcm.AudioError::UnsupportedChannels(target)
  }
}

///|
pub fn resample(
  pcm : @pcm.Pcm,
  target_rate : Int32,
  options~ : ResampleOptions = ResampleOptions::default(),
) -> @pcm.Pcm raise @pcm.AudioError {
  if target_rate <= 0 {
    raise @pcm.AudioError::UnsupportedSampleRate(target_rate)
  }
  let source = convert_channels(pcm, options.channels)
  let frames = source.frames()
  if source.sample_rate == target_rate {
    let copied : Array[Float] = []
    for sample in source.samples {
      copied.push(sample)
    }
    return @pcm.Pcm::new(target_rate, source.channels, copied)
  }
  let divisor = gcd(source.sample_rate, target_rate)
  let u = target_rate / divisor
  let d = source.sample_rate / divisor
  let taps = taps_per_phase(options.quality)
  let beta = kaiser_beta(options.quality)
  let minimum = if source.sample_rate < target_rate {
    source.sample_rate
  } else {
    target_rate
  }
  let cutoff = 0.45 *
    minimum.to_double() /
    (source.sample_rate.to_double() * u.to_double())
  let prototype = build_prototype(u, taps, beta, cutoff)
  let center = taps * u / 2
  let out_frames = ((
    frames.to_int64() * target_rate.to_int64() +
    source.sample_rate.to_int64() -
    1L
  ) /
  source.sample_rate.to_int64()).to_int()
  let out : Array[Float] = []
  let channels = source.channels
  for m in 0..<out_frames {
    let shifted = m.to_int64() * d.to_int64() + center.to_int64()
    let base = (shifted / u.to_int64()).to_int()
    let phase = (shifted % u.to_int64()).to_int()
    for channel in 0..<channels {
      let mut sum = 0.0
      let mut coefficient = phase
      let mut index = base
      while coefficient < prototype.length() {
        if index >= 0 && index < frames {
          sum = sum +
            prototype[coefficient] *
            source.samples[index * channels + channel].to_double()
        }
        coefficient = coefficient + u
        index = index - 1
      }
      out.push(Float::from_double(sum))
    }
  }
  @pcm.Pcm::new(target_rate, channels, out)
}
