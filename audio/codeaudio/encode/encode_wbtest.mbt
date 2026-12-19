// 白盒测试：不经过量化时，分析与合成必须互为逆变换（验证 2/N 缩放与
// 前置 hop 个零样本的帧对齐）。

///|
test "analysis and synthesis roundtrip reaches 90 dB" {
  let hop : Int32 = 512
  let samples : Int32 = 4096
  let framed = (samples + hop - 1) / hop
  let analysis_frames = framed + 1
  let signal = FixedArray::make(framed * hop + 2 * hop, 0.0)
  for i in 0..<samples {
    let low = 0.4 * @math.sin(2.0 * @math.PI * 440.0 * i.to_double() / 16000.0)
    let high = 0.2 *
      @math.sin(2.0 * @math.PI * 1300.0 * i.to_double() / 16000.0)
    signal[hop + i] = low + high
  }
  let window = @dsp.sine_window(2 * hop)
  let basis = @dsp.mdct_basis(hop)
  let mix : FixedArray[Float] = FixedArray::make(samples + 3 * hop, 0.0)
  for frame in 0..<analysis_frames {
    let spectrum = analyze_frame(signal, frame * hop, window, hop)
    @dsp.overlap_add_frame(mix, frame * hop, spectrum, basis)
  }
  let mut energy = 0.0
  let mut error = 0.0
  for i in hop..<(samples - hop) {
    let reference = signal[hop + i]
    let difference = mix[hop + i].to_double() - reference
    energy = energy + reference * reference
    error = error + difference * difference
  }
  assert_true(error > 0.0)
  assert_true(10.0 * @math.log10(energy / error) >= 90.0)
}
