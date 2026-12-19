///|
test "encode i16 wav header and roundtrip" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.0, 0.5, -0.5, 1.0, -1.0])
  let bytes = @wav.wav_encode(pcm)
  assert_true(bytes.length() == 44 + 5 * 2)
  assert_eq(bytes[0], b'R')
  assert_eq(bytes[1], b'I')
  assert_eq(bytes[2], b'F')
  assert_eq(bytes[3], b'F')
  assert_eq(bytes[8], b'W')
  assert_eq(bytes[12], b'f')
  assert_eq(bytes[36], b'd')
  let decoded = @wav.wav_decode(bytes)
  assert_eq(decoded.sample_rate, 16000)
  assert_eq(decoded.channels, 1)
  assert_eq(decoded.samples.length(), 5)
  for i in 0..<5 {
    assert_true(
      (decoded.samples[i].to_double() - pcm.samples[i].to_double()).abs() <=
      1.0 / 32768.0,
    )
  }
}

///|
test "f32 wav roundtrip is exact" {
  let samples : Array[Float] = [0.1, -0.25, 0.3333333, 0.0]
  let pcm = @pcm.Pcm::new(16000, 1, samples)
  let bytes = @wav.wav_encode(pcm, options={
    format: @pcm.SampleFormat::F32,
    dither: false,
  })
  let decoded = @wav.wav_decode(bytes)
  for i in 0..<samples.length() {
    assert_eq(decoded.samples[i], samples[i])
  }
}

///|
test "reject invalid wav header" {
  let mut matched = false
  try {
    let _ = @wav.wav_decode(b"not a wave file")
  } catch {
    @pcm.AudioError::InvalidHeader(_) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "reject truncated wav data" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.0, 0.25, -0.25])
  let bytes = @wav.wav_encode(pcm)
  let truncated = bytes[0:bytes.length() - 2].to_owned()
  let mut matched = false
  try {
    let _ = @wav.wav_decode(truncated)
  } catch {
    @pcm.AudioError::TruncatedInput(_, _) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}
