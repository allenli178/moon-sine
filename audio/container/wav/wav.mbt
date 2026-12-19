// 零依赖 WAV 读写。M1 以写出 i16 PCM 为主，同时提供 f32/24/32/8-bit
// 与一个最小读取器，便于 CLI 与负例测试。

///|
pub(all) struct WavEncodeOptions {
  format : @pcm.SampleFormat
  dither : Bool
}

///|
pub fn WavEncodeOptions::default() -> WavEncodeOptions {
  { format: @pcm.SampleFormat::I16, dither: false, }
}

///|
pub(all) struct WavDecodeOptions {
  target_channels : Int32
  clamp : Bool
}

///|
pub fn WavDecodeOptions::default() -> WavDecodeOptions {
  { target_channels: 0, clamp: true, }
}

///|
fn sample_bytes(format : @pcm.SampleFormat) -> Int32 {
  match format {
    U8 => 1
    I16 => 2
    I24 => 3
    I32 => 4
    F32 => 4
    F64 => 8
  }
}

///|
fn format_tag(format : @pcm.SampleFormat) -> Int32 {
  match format {
    F32 | F64 => 3
    _ => 1
  }
}

///|
pub fn wav_encode(
  pcm : @pcm.Pcm,
  options~ : WavEncodeOptions = WavEncodeOptions::default(),
) -> Bytes raise @pcm.AudioError {
  let _ = options.dither
  let format = options.format
  match format {
    F64 =>
      raise @pcm.AudioError::UnsupportedFormat(
        "WAV F64 encoding is not implemented",
      )
    _ => ()
  }
  let bytes_per_sample = sample_bytes(format)
  let block_align = bytes_per_sample * pcm.channels
  let data_length = pcm.samples.length() * bytes_per_sample
  let buffer = @buffer.Buffer::Buffer(capacity=44 + data_length)
  buffer.write_bytesview(b"RIFF")
  buffer.write_int_le(36 + data_length)
  buffer.write_bytesview(b"WAVE")
  buffer.write_bytesview(b"fmt ")
  buffer.write_int_le(16)
  buffer.write_int16_le(Int16::from_int(format_tag(format)))
  buffer.write_int16_le(Int16::from_int(pcm.channels))
  buffer.write_int_le(pcm.sample_rate)
  buffer.write_int_le(pcm.sample_rate * block_align)
  buffer.write_int16_le(Int16::from_int(block_align))
  buffer.write_int16_le(Int16::from_int(bytes_per_sample * 8))
  buffer.write_bytesview(b"data")
  buffer.write_int_le(data_length)
  for sample in pcm.samples {
    match format {
      U8 => {
        let limited = sample.clamp(min=-1.0, max=1.0 - 1.0 / 128.0)
        let value = (limited * 128.0).round().to_int() + 128
        buffer.write_byte(value.to_byte())
      }
      I16 => buffer.write_int16_le(@pcm.float_to_i16(sample))
      I24 => {
        let limited = sample.clamp(min=-1.0, max=1.0 - 1.0 / 8388608.0)
        let value = (limited * 8388608.0).round().to_int()
        buffer.write_byte(value.to_byte())
        buffer.write_byte((value >> 8).to_byte())
        buffer.write_byte((value >> 16).to_byte())
      }
      I32 => {
        let limited = sample.clamp(min=-1.0, max=1.0 - 1.0 / 2147483648.0)
        let value = (limited.to_double() * 2147483648.0).round().to_int64()
        buffer.write_int_le(value.to_int())
      }
      F32 | F64 => buffer.write_float_le(sample)
    }
  }
  buffer.to_bytes()
}

///|
fn read_u16(bytes : Bytes, offset : Int32) -> Int32 raise @pcm.AudioError {
  if offset + 2 > bytes.length() {
    raise @pcm.AudioError::TruncatedInput(offset, offset + 2 - bytes.length())
  }
  bytes[offset].to_int() | (bytes[offset + 1].to_int() << 8)
}

///|
fn read_u32(bytes : Bytes, offset : Int32) -> Int32 raise @pcm.AudioError {
  if offset + 4 > bytes.length() {
    raise @pcm.AudioError::TruncatedInput(offset, offset + 4 - bytes.length())
  }
  bytes[offset].to_int() |
  (bytes[offset + 1].to_int() << 8) |
  (bytes[offset + 2].to_int() << 16) |
  (bytes[offset + 3].to_int() << 24)
}

///|
fn has_tag(bytes : Bytes, offset : Int32, tag : Bytes) -> Bool {
  if offset + tag.length() > bytes.length() {
    return false
  }
  for i in 0..<tag.length() {
    if bytes[offset + i] != tag[i] {
      return false
    }
  }
  true
}

///|
fn decode_pcm_sample(
  bytes : Bytes,
  offset : Int32,
  format : @pcm.SampleFormat,
) -> Float raise @pcm.AudioError {
  match format {
    U8 => Float::from_int(bytes[offset].to_int() - 128) / 128.0
    I16 => @pcm.i16_to_float(Int16::from_int(read_u16(bytes, offset)))
    I24 => {
      let value = bytes[offset].to_int() |
        (bytes[offset + 1].to_int() << 8) |
        (bytes[offset + 2].to_int() << 16)
      let signed = if (value & 0x800000) != 0 {
        value - 0x1000000
      } else {
        value
      }
      Float::from_int(signed) / 8388608.0
    }
    I32 => {
      let value = read_u32(bytes, offset)
      Float::from_int(value) / 2147483648.0
    }
    F32 => {
      let value = read_u32(bytes, offset)
      Float::reinterpret_from_uint(value.reinterpret_as_uint())
    }
    F64 =>
      raise @pcm.AudioError::UnsupportedFormat(
        "WAV F64 decoding is not implemented",
      )
  }
}

///|
pub fn wav_decode(
  bytes : Bytes,
  options~ : WavDecodeOptions = WavDecodeOptions::default(),
) -> @pcm.Pcm raise @pcm.AudioError {
  let _ = options.clamp
  if bytes.length() < 12 {
    raise @pcm.AudioError::TruncatedInput(0, 12 - bytes.length())
  }
  if !has_tag(bytes, 0, b"RIFF") || !has_tag(bytes, 8, b"WAVE") {
    raise @pcm.AudioError::InvalidHeader("expected RIFF/WAVE")
  }
  let mut offset = 12
  let mut channels = 0
  let mut rate = 0
  let mut bits = 0
  let mut format = @pcm.SampleFormat::I16
  let mut data_offset = -1
  let mut data_length = 0
  while offset + 8 <= bytes.length() {
    let id_offset = offset
    let size = read_u32(bytes, offset + 4)
    offset = offset + 8
    if has_tag(bytes, id_offset, b"fmt ") {
      if size < 16 || offset + size > bytes.length() {
        raise @pcm.AudioError::TruncatedInput(offset, size)
      }
      let tag = read_u16(bytes, offset)
      channels = read_u16(bytes, offset + 2)
      rate = read_u32(bytes, offset + 4)
      bits = read_u16(bytes, offset + 14)
      format = match (tag, bits) {
        (1, 8) => @pcm.SampleFormat::U8
        (1, 16) => @pcm.SampleFormat::I16
        (1, 24) => @pcm.SampleFormat::I24
        (1, 32) => @pcm.SampleFormat::I32
        (3, 32) => @pcm.SampleFormat::F32
        (3, 64) => @pcm.SampleFormat::F64
        _ =>
          raise @pcm.AudioError::UnsupportedFormat(
            "WAV format tag \{tag} with \{bits} bits",
          )
      }
    } else if has_tag(bytes, id_offset, b"data") {
      data_offset = offset
      data_length = size
    }
    offset = offset + size
    if offset % 2 == 1 {
      offset = offset + 1
    }
  }
  if channels == 0 || rate == 0 || data_offset < 0 {
    raise @pcm.AudioError::InvalidHeader("missing fmt or data chunk")
  }
  if channels < 1 || channels > 2 {
    raise @pcm.AudioError::UnsupportedChannels(channels)
  }
  if data_offset + data_length > bytes.length() {
    raise @pcm.AudioError::TruncatedInput(
      data_offset + bytes.length() - data_offset,
      data_offset + data_length - bytes.length(),
    )
  }
  let sample_width = sample_bytes(format)
  let frame_count = data_length / (sample_width * channels)
  let samples : Array[Float] = []
  for frame in 0..<frame_count {
    for channel in 0..<channels {
      let index = data_offset + (frame * channels + channel) * sample_width
      samples.push(decode_pcm_sample(bytes, index, format))
    }
  }
  @pcm.Pcm::new(rate, channels, samples)
}
