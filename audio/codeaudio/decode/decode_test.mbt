// 与官方 JS 解码器逐样本对照（金标由 tools/js_oracle.mjs 生成）。

///|
fn gold_samples(base64_text : String) -> Array[Float] raise {
  let bytes = @base64.decode(base64_text)
  let out : Array[Float] = []
  let count = bytes.length() / 4
  for i in 0..<count {
    let offset = i * 4
    let bits = bytes[offset].to_int() |
      (bytes[offset + 1].to_int() << 8) |
      (bytes[offset + 2].to_int() << 16) |
      (bytes[offset + 3].to_int() << 24)
    out.push(Float::reinterpret_from_int(bits))
  }
  out
}

///|
fn max_abs_diff(actual : Array[Float], expected : Array[Float]) -> Double {
  let mut maximum = 0.0
  let count = if actual.length() < expected.length() {
    actual.length()
  } else {
    expected.length()
  }
  for i in 0..<count {
    let difference = (actual[i].to_double() - expected[i].to_double()).abs()
    if difference > maximum {
      maximum = difference
    }
  }
  maximum
}

///|
/// 金标断言。`BitExact` 路径必须与官方 JS 逐比特一致（tolerance = 0）；
/// `Fast`（FFT-MDCT）与 JS 的差异只剩参考实现自身的 f32 累加噪声：官方
/// 逐 bin 单独回写，FFT 版整帧算完后每样本每帧回写一次，结果更贴近 f64
/// 精确值。设计 L1 的口径是相对误差 ≤ 1e-6；各夹具实测 max_abs 见
/// docs/benchmark.md 第 0.7 节，绝对值容差按满幅 1.0 折算，最坏夹具
/// （限幅前峰值 1.82、30 ULP）取 2e-6。
fn assert_golden(
  svg : String,
  base64_text : String,
  profile : String,
  hop : Int32,
  frames : Int32,
  peak : Float,
  limited : Bool,
  mode : @decode.SynthesisMode,
  tolerance : Double,
) -> Unit raise {
  let expected = gold_samples(base64_text)
  let audio = @decode.decode_svg(svg, options={
    ..@decode.DecodeOptions::default(),
    synthesis: mode,
  })
  assert_eq(audio.pcm.samples.length(), expected.length())
  let difference = max_abs_diff(audio.pcm.samples, expected)
  assert_true(difference <= tolerance)
  assert_eq(audio.pcm.sample_rate, 16000)
  assert_eq(audio.pcm.channels, 1)
  assert_eq(audio.report.info.profile, profile)
  assert_eq(audio.report.info.hop, hop)
  assert_eq(audio.report.info.frames, frames)
  assert_eq(audio.report.info.samples, 4096)
  assert_true(
    (audio.report.peak_before_limit.to_double() - peak.to_double()).abs() <=
    1.0e-5,
  )
  assert_eq(audio.report.limited, limited)
}

///|
test "golden fixture a: hop 512 sparse bins" {
  assert_golden(
    @fixtures.fixture_a_svg,
    @fixtures.fixture_a_pcm_b64,
    "mdct-r16000-h512-q9-legacybg",
    512,
    8,
    0.27823216,
    false,
    @decode.SynthesisMode::BitExact,
    0.0,
  )
  assert_golden(
    @fixtures.fixture_a_svg,
    @fixtures.fixture_a_pcm_b64,
    "mdct-r16000-h512-q9-legacybg",
    512,
    8,
    0.27823216,
    false,
    @decode.SynthesisMode::Fast,
    1.0e-6,
  )
}

///|
test "golden fixture b: hop 1024 dense bins and peak limit" {
  assert_golden(
    @fixtures.fixture_b_svg,
    @fixtures.fixture_b_pcm_b64,
    "mdct-r16000-h1024-q9-legacybg",
    1024,
    4,
    1.8234619,
    true,
    @decode.SynthesisMode::BitExact,
    0.0,
  )
  assert_golden(
    @fixtures.fixture_b_svg,
    @fixtures.fixture_b_pcm_b64,
    "mdct-r16000-h1024-q9-legacybg",
    1024,
    4,
    1.8234619,
    true,
    @decode.SynthesisMode::Fast,
    2.0e-6,
  )
}

///|
test "golden fixture c: hop 128 and three segments" {
  assert_golden(
    @fixtures.fixture_c_svg,
    @fixtures.fixture_c_pcm_b64,
    "mdct-r16000-h128-q9-legacybg",
    128,
    32,
    0.53311807,
    false,
    @decode.SynthesisMode::BitExact,
    0.0,
  )
  assert_golden(
    @fixtures.fixture_c_svg,
    @fixtures.fixture_c_pcm_b64,
    "mdct-r16000-h128-q9-legacybg",
    128,
    32,
    0.53311807,
    false,
    @decode.SynthesisMode::Fast,
    1.0e-6,
  )
}

///|
test "decoding is deterministic" {
  let first = @decode.decode_svg(@fixtures.fixture_a_svg)
  let second = @decode.decode_svg(@fixtures.fixture_a_svg)
  assert_eq(first.pcm.samples.length(), second.pcm.samples.length())
  for i in 0..<first.pcm.samples.length() {
    assert_eq(first.pcm.samples[i], second.pcm.samples[i])
  }
}

///|
test "probe reports metadata without synthesizing" {
  let info = @decode.probe_svg(@fixtures.fixture_c_svg)
  assert_eq(info.profile, "mdct-r16000-h128-q9-legacybg")
  assert_eq(info.sample_rate, 16000)
  assert_eq(info.hop, 128)
  assert_eq(info.frames, 32)
  assert_eq(info.segments, 3)
  assert_eq(info.samples, 4096)
  assert_eq(info.band_edges_hz, [
    0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, 8000,
  ])
  assert_true(info.explicit_coefficients > 0)
  assert_true(info.noise_bins > 0)
}
