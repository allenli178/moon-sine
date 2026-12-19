// 解码热点函数的白盒基准（`moon bench`）。直接构造 ParsedTrack，
// 让阶段计时只覆盖反量化与 IMDCT/OLA，不含 SVG 解析。
// 运行：moon bench --release --target native audio/codeaudio/decode

///|
fn bench_track(hop : Int32, frames : Int32) -> ParsedTrack {
  let bins = FixedArray::make(frames * hop, 9)
  let gains = FixedArray::make(frames, -24)
  let noise_values : Array[FixedArray[Double]] = []
  for _ in 0..<11 {
    noise_values.push(FixedArray::make(frames, -120.0))
  }
  {
    meta: {
      profile: {
        rate: 16000,
        hop,
        q_levels: 9,
        noise: @profile.NoiseMode::LegacyBg,
      },
      sample_rate: 16000,
      hop,
      samples: frames * hop,
      noise_gain: 0.5,
      peak_limit: 0.0,
      segments: [],
      noise: { bands: [], },
    },
    bins,
    gains,
    frame_count: frames,
    noise_values,
    explicit_coefficients: frames * hop,
    noise_bins: 0,
  }
}

///|
test "decode-dequant-frame-hop512-dense" (b : @bench.T) {
  let track = bench_track(512, 188)
  let edges = track.meta.profile.band_edges_bin()
  let amplitudes = FixedArray::make(512, 0.0)
  let generator = @noise.NoiseGen::new()
  b.bench(
    name="decode-dequant-frame-hop512-dense",
    fn() { frame_amplitudes(track, 0, edges, generator, amplitudes) },
    count=50,
  )
}

///|
test "decode-imdct-ola-frame-hop512" (b : @bench.T) {
  let plan = @dsp.MdctPlan::new(512)
  let window = @dsp.sine_window(1024)
  let amplitudes = FixedArray::make(512, 1.0)
  let mix : FixedArray[Float] = FixedArray::make(2048 + 1536, 0.0)
  b.bench(
    name="decode-imdct-ola-frame-hop512",
    fn() { @dsp.overlap_add_frame_fft(mix, 512, amplitudes, plan, window) },
    count=20,
  )
}

///|
test "decode-imdct-ola-frame-hop512-naive" (b : @bench.T) {
  let basis = @dsp.mdct_basis(512)
  let amplitudes = FixedArray::make(512, 1.0)
  let mix : FixedArray[Float] = FixedArray::make(2048 + 1536, 0.0)
  b.bench(
    name="decode-imdct-ola-frame-hop512-naive",
    fn() { @dsp.overlap_add_frame(mix, 512, amplitudes, basis) },
    count=20,
  )
}

///|
test "decode-imdct-ola-frame-hop1536" (b : @bench.T) {
  let plan = @dsp.MdctPlan::new(1536)
  let window = @dsp.sine_window(3072)
  let amplitudes = FixedArray::make(1536, 1.0)
  let mix : FixedArray[Float] = FixedArray::make(4096 + 2 * 1536, 0.0)
  b.bench(
    name="decode-imdct-ola-frame-hop1536",
    fn() { @dsp.overlap_add_frame_fft(mix, 1536, amplitudes, plan, window) },
    count=20,
  )
}

///|
test "decode-imdct-ola-frame-hop1536-naive" (b : @bench.T) {
  let window = @dsp.sine_window(3072)
  let amplitudes = FixedArray::make(1536, 1.0)
  let mix : FixedArray[Float] = FixedArray::make(4096 + 2 * 1536, 0.0)
  b.bench(
    name="decode-imdct-ola-frame-hop1536-naive",
    fn() { @dsp.overlap_add_frame_streaming(mix, 1536, amplitudes, window) },
    count=20,
  )
}
