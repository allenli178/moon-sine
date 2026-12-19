// 编码热点函数的白盒基准（`moon bench`）：分析 MDCT、逐帧量化与序列化。
// 循环体与 encode_metadata 中的实现保持一致，只把逐帧状态预先准备好。
// 运行：moon bench --release --target native audio/codeaudio/encode

///|
fn bench_signal(hop : Int32, frames : Int32) -> FixedArray[Double] {
  let length = frames * hop + 2 * hop
  let signal = FixedArray::make(length, 0.0)
  for i in 0..<length {
    signal[i] = 0.5 *
      @math.sin(2.0 * @math.PI * 440.0 * i.to_double() / 16000.0)
  }
  signal
}

///|
test "encode-mdct-frame-hop512" (b : @bench.T) {
  let hop = 512
  let window = @dsp.sine_window(2 * hop)
  let plan = @dsp.MdctPlan::new(hop)
  let signal = bench_signal(hop, 64)
  b.bench(
    name="encode-mdct-frame-hop512",
    fn() { let _ = analyze_frame_fft(signal, 0, window, plan) },
    count=20,
  )
}

///|
test "encode-mdct-frame-hop512-naive" (b : @bench.T) {
  let hop = 512
  let window = @dsp.sine_window(2 * hop)
  let signal = bench_signal(hop, 64)
  b.bench(
    name="encode-mdct-frame-hop512-naive",
    fn() { let _ = analyze_frame(signal, 0, window, hop) },
    count=20,
  )
}

///|
test "encode-quantize-frame-hop512" (b : @bench.T) {
  let hop = 512
  let window = @dsp.sine_window(2 * hop)
  let signal = bench_signal(hop, 64)
  let spectrum = analyze_frame(signal, 0, window, hop)
  let profile : @profile.Profile = {
    rate: 16000,
    hop,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
  }
  let edges = profile.band_edges_bin()
  b.bench(
    name="encode-quantize-frame-hop512",
    fn() {
      let gain = best_row_gain(spectrum, 0.1)
      let codes = FixedArray::make(hop, 0)
      for k in 0..<hop {
        codes[k] = @quant.quantize(spectrum[k], gain)
      }
      let _ = select_runs(codes, spectrum, profile, 16, 96)
      let rms = FixedArray::make(11, 0.0)
      for band in 0..<11 {
        let mut energy = 0.0
        let mut count = 0
        for k in edges[band]..<edges[band + 1] {
          if codes[k] == 0 {
            let value = spectrum[k]
            energy = energy + value * value
            count = count + 1
          }
        }
        if count > 0 {
          rms[band] = (energy / count.to_double()).sqrt()
        }
      }
      ignore(rms)
    },
    count=20,
  )
}

///|
test "encode-serialize-metadata-188frames" (b : @bench.T) {
  let hop = 512
  let frames = 188
  let analysis_frames = frames + 1
  let profile : @profile.Profile = {
    rate: 16000,
    hop,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
  }
  let row_gains = FixedArray::make(analysis_frames, -24)
  let segment_gains : Array[Int32] = []
  for _ in 0..<((analysis_frames + 15) / 16) {
    segment_gains.push(-24)
  }
  let row_runs : Array[Array[EncRun]] = []
  let row_rms : Array[FixedArray[Double]] = []
  for frame in 0..<analysis_frames {
    if frame * hop >= 1_440_000 {
      break
    }
    let runs : Array[EncRun] = []
    for run in 0..<6 {
      runs.push({
        start: run * 16,
        coeffs: [9, 8, 7, 6, 5, 4, 3, 2, 1, 0, -1, -2, -3, -4, -5, -6],
      })
    }
    row_runs.push(runs)
    row_rms.push(FixedArray::make(11, 0.0))
  }
  b.bench(
    name="encode-serialize-metadata-188frames",
    fn() {
      let _ = try! build_metadata(
        profile,
        frames * hop,
        frames,
        true,
        segment_gains,
        row_gains,
        row_runs,
        row_rms,
      )
    },
    count=10,
  )
}
