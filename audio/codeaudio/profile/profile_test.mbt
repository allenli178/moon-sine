///|
test "parse all supported hops" {
  for hop in @profile.allowed_hops {
    let text = "mdct-r16000-h\{hop}-q9-legacybg"
    let profile = @profile.Profile::parse(text)
    assert_eq(profile.hop, hop)
    assert_eq(profile.rate, 16000)
    assert_eq(profile.q_levels, 9)
    assert_true(profile.noise is @profile.NoiseMode::LegacyBg)
    assert_eq(profile.to_string(), text)
  }
}

///|
test "band edges match the official decoder" {
  let hop512 = @profile.Profile::parse("mdct-r16000-h512-q9-legacybg")
  assert_eq(hop512.band_edges_hz(), [
    0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, 8000,
  ])
  assert_eq(hop512.band_edges_bin(), [
    0, 10, 19, 32, 51, 77, 115, 160, 224, 301, 397, 512,
  ])
  let hop1024 = @profile.Profile::parse("mdct-r16000-h1024-q9-legacybg")
  assert_eq(hop1024.band_edges_bin(), [
    0, 19, 38, 64, 102, 154, 230, 320, 448, 602, 794, 1024,
  ])
  let hop128 = @profile.Profile::parse("mdct-r16000-h128-q9-legacybg")
  assert_eq(hop128.band_edges_bin(), [
    0, 2, 5, 8, 13, 19, 29, 40, 56, 75, 99, 128,
  ])
}

///|
test "derive frame counts" {
  let profile = @profile.Profile::parse("mdct-r16000-h512-q9-legacybg")
  assert_eq(profile.declared_frames(70400), 138)
  assert_eq(profile.synthesis_frames(70400), 139)
  assert_eq(profile.declared_frames(4096), 8)
  assert_eq(profile.synthesis_frames(4096), 9)
}

///|
test "reject invalid hop, quantizer and rate" {
  let mut hop_error = false
  try {
    let _ = @profile.Profile::parse("mdct-r16000-h500-q9-legacybg")
  } catch {
    @ca_error.CodeAudioError::InvalidHop(500) => hop_error = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(hop_error)

  let mut quant_error = false
  try {
    let _ = @profile.Profile::parse("mdct-r16000-h512-q8-legacybg")
  } catch {
    @ca_error.CodeAudioError::UnsupportedQuantizer(8) => quant_error = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(quant_error)

  let mut rate_error = false
  try {
    let _ = @profile.Profile::parse("mdct-r48000-h512-q9-legacybg")
  } catch {
    @ca_error.CodeAudioError::InvalidSampleRate(48000) => rate_error = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(rate_error)
}

///|
test "next bin edge matches coarse partitions" {
  let profile = @profile.Profile::parse("mdct-r16000-h512-q9-legacybg")
  assert_eq(profile.next_bin_edge(0), 32)
  assert_eq(profile.next_bin_edge(31), 32)
  assert_eq(profile.next_bin_edge(32), 128)
  assert_eq(profile.next_bin_edge(127), 128)
  assert_eq(profile.next_bin_edge(400), 512)
}
