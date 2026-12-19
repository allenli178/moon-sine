// 黑盒测试：Pcm 的公开契约。

///|
test "pcm frames and duration" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.0, 0.5, -0.5, 1.0])
  assert_eq(pcm.frames(), 4)
  assert_eq(pcm.duration_ms(), 0.25)
  assert_eq(pcm.peak(), 1.0)
}

///|
test "pcm rejects invalid channels" {
  let mut matched = false
  try {
    let _ = @pcm.Pcm::new(16000, 3, [0.0])
  } catch {
    @pcm.AudioError::UnsupportedChannels(3) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "pcm rejects invalid sample rate" {
  let mut matched = false
  try {
    let _ = @pcm.Pcm::new(0, 1, [0.0])
  } catch {
    @pcm.AudioError::UnsupportedSampleRate(0) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "pcm rejects ragged interleaved data" {
  let mut matched = false
  try {
    let _ = @pcm.Pcm::new(16000, 2, [0.0, 1.0, 0.5])
  } catch {
    @pcm.AudioError::InvalidHeader(_) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "i16 conversion clamps and rounds" {
  assert_eq(@pcm.float_to_i16(0.0), 0)
  assert_eq(@pcm.float_to_i16(1.0), 32767)
  assert_eq(@pcm.float_to_i16(-1.0), -32768)
  assert_eq(@pcm.float_to_i16(0.5), 16384)
  assert_eq(@pcm.float_to_i16(1.5), 32767)
}
