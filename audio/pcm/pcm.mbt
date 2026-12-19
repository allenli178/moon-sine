// PCM 是库内部唯一的音频表示：交错、f32、标称满刻度 ±1.0。

///|
pub(all) enum SampleFormat {
  U8
  I16
  I24
  I32
  F32
  F64
}

///|
pub(all) suberror AudioError {
  UnsupportedFormat(String)
  TruncatedInput(Int32, Int32)
  InvalidHeader(String)
  UnsupportedChannels(Int32)
  UnsupportedSampleRate(Int32)
  EmptyInput
}

///|
pub fn SampleFormat::all() -> Array[SampleFormat] {
  [U8, I16, I24, I32, F32, F64]
}

///|
pub fn SampleFormat::bits_per_sample(self : SampleFormat) -> Int32 {
  match self {
    U8 => 8
    I16 => 16
    I24 => 24
    I32 => 32
    F32 => 32
    F64 => 64
  }
}

///|
pub(all) struct Pcm {
  sample_rate : Int32
  channels : Int32
  samples : Array[Float]
}

///|
pub fn Pcm::new(
  sample_rate : Int32,
  channels : Int32,
  samples : Array[Float],
) -> Pcm raise AudioError {
  if sample_rate <= 0 {
    raise AudioError::UnsupportedSampleRate(sample_rate)
  }
  if channels < 1 || channels > 2 {
    raise AudioError::UnsupportedChannels(channels)
  }
  if samples.length() == 0 {
    raise AudioError::EmptyInput
  }
  if samples.length() % channels != 0 {
    raise AudioError::InvalidHeader(
      "sample count \{samples.length()} is not divisible by \{channels} channels",
    )
  }
  { sample_rate, channels, samples, }
}

///|
pub fn Pcm::frames(self : Pcm) -> Int32 {
  self.samples.length() / self.channels
}

///|
pub fn Pcm::duration_ms(self : Pcm) -> Double {
  self.frames().to_double() * 1000.0 / self.sample_rate.to_double()
}

///|
pub fn Pcm::peak(self : Pcm) -> Float {
  let mut peak : Float = 0.0
  for sample in self.samples {
    let value = sample.abs()
    if value > peak {
      peak = value
    }
  }
  peak
}

///|
/// 把 f32 样本转换为 i16：先 clamp 到 [-1, 1 - 1/32768]，再四舍五入。
pub fn Pcm::to_i16_samples(self : Pcm) -> Array[Int16] {
  let out : Array[Int16] = []
  for sample in self.samples {
    out.push(float_to_i16(sample))
  }
  out
}

///|
pub fn float_to_i16(value : Float) -> Int16 {
  let limited = value.clamp(min=-1.0, max=1.0 - 1.0 / 32768.0)
  let scaled = limited * 32768.0
  let rounded = scaled.round()
  Int16::from_int(rounded.to_int())
}

///|
pub fn i16_to_float(value : Int16) -> Float {
  Float::from_int(value.to_int()) / 32768.0
}
