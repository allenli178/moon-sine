// 夹具自身的最小回归：保证 dense SVG 与 PCM 生成器在四个目标上行为一致。

///|
test "waveform_pcm length and determinism" {
  let pcm = @fixtures.waveform_pcm(@fixtures.Waveform::Tone, 16000, 2, 160)
  inspect(pcm.frames(), content="160")
  inspect(pcm.samples.length(), content="320")
  let again = @fixtures.waveform_pcm(@fixtures.Waveform::Tone, 16000, 2, 160)
  assert_true(pcm.samples == again.samples)
}

///|
test "dense fixture decodes to requested length" {
  let svg = @fixtures.dense_svg(16000, 512, 16000)
  let audio = try! @decode.decode_svg(svg)
  inspect(audio.pcm.frames(), content="16000")
  // 33 个合成帧 × 512 个显式系数。
  inspect(audio.report.info.explicit_coefficients, content="16896")
  inspect(audio.report.info.noise_bins, content="0")
}
