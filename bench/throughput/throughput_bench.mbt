// 库级吞吐基准：只用公开 API，native / wasm / js 三个目标都能跑同一套场景。
// 运行：moon bench --release --target native bench
//       moon bench --release --target wasm bench
//       moon bench --release --target js bench
//
// 名称后缀的 1s/10s/60s 对应 16000 样本/秒的输入长度，便于把 @bench 的
// 每次操作耗时换算成 samples/s 与实时倍率。

///|
let bench_rate : Int32 = 16000

///|
fn bench_sparse_svg(frames : Int32) -> String {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    frames,
  )
  let template = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
  try! @encode.encode_svg(pcm, template, options={
    sample_rate: bench_rate,
    hop: 512,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
    max_run: 16,
    max_coefficients_per_frame: 96,
    gain_step_db: 0.1,
    apply_peak_limit: true,
  })
}

///|
test "decode-dense-1s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 16000)
  b.bench(
    name="decode-dense-1s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=10,
  )
}

///|
test "decode-dense-10s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 160000)
  b.bench(
    name="decode-dense-10s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=10,
  )
}

///|
test "decode-dense-60s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 960000)
  b.bench(
    name="decode-dense-60s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=3,
  )
}

///|
/// FFT 合成路径（`--synthesis fast`）的吞吐，用来和默认的逐 bin f32
/// 路径（`decode-dense-60s` / `decode-dense-hop1536-10s`）直接对照。
fn fast_decode_options() -> @decode.DecodeOptions {
  {
    ..@decode.DecodeOptions::default(),
    synthesis: @decode.SynthesisMode::Fast,
  }
}

///|
test "decode-dense-60s-fft" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 960000)
  b.bench(
    name="decode-dense-60s-fft",
    fn() { let _ = try! @decode.decode_svg(svg, options=fast_decode_options()) },
    count=3,
  )
}

///|
test "probe-dense-10s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 160000)
  b.bench(
    name="probe-dense-10s",
    fn() { let _ = try! @decode.probe_svg(svg) },
    count=10,
  )
}

///|
test "xml-parse-dense-10s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 512, 160000)
  b.bench(
    name="xml-parse-dense-10s",
    fn() { let _ = try! @xml.parse(svg) },
    count=10,
  )
}

///|
test "decode-sparse-1s" (b : @bench.T) {
  let svg = bench_sparse_svg(16000)
  b.bench(
    name="decode-sparse-1s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=10,
  )
}

///|
test "decode-sparse-10s" (b : @bench.T) {
  let svg = bench_sparse_svg(160000)
  b.bench(
    name="decode-sparse-10s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=10,
  )
}

///|
test "decode-sparse-60s" (b : @bench.T) {
  let svg = bench_sparse_svg(960000)
  b.bench(
    name="decode-sparse-60s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=3,
  )
}

///|
test "decode-dense-hop128-10s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 128, 160000)
  b.bench(
    name="decode-dense-hop128-10s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=10,
  )
}

///|
test "decode-dense-hop1536-10s" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 1536, 160000)
  b.bench(
    name="decode-dense-hop1536-10s",
    fn() { let _ = try! @decode.decode_svg(svg) },
    count=5,
  )
}

///|
test "decode-dense-hop1536-10s-fft" (b : @bench.T) {
  let svg = @fixtures.dense_svg(bench_rate, 1536, 160000)
  b.bench(
    name="decode-dense-hop1536-10s-fft",
    fn() { let _ = try! @decode.decode_svg(svg, options=fast_decode_options()) },
    count=5,
  )
}

///|
fn bench_options() -> @encode.EncodeOptions {
  {
    sample_rate: bench_rate,
    hop: 512,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
    max_run: 16,
    max_coefficients_per_frame: 96,
    gain_step_db: 0.1,
    apply_peak_limit: true,
  }
}

///|
test "encode-mono-tone-1s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    16000,
  )
  b.bench(
    name="encode-mono-tone-1s",
    fn() { let _ = try! @encode.encode_metadata(pcm, options=bench_options()) },
    count=10,
  )
}

///|
test "encode-mono-tone-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    160000,
  )
  b.bench(
    name="encode-mono-tone-10s",
    fn() { let _ = try! @encode.encode_metadata(pcm, options=bench_options()) },
    count=10,
  )
}

///|
test "encode-mono-tone-60s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    960000,
  )
  b.bench(
    name="encode-mono-tone-60s",
    fn() { let _ = try! @encode.encode_metadata(pcm, options=bench_options()) },
    count=2,
  )
}

///|
test "encode-mono-noise-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::WhiteNoise,
    bench_rate,
    1,
    160000,
  )
  b.bench(
    name="encode-mono-noise-10s",
    fn() { let _ = try! @encode.encode_metadata(pcm, options=bench_options()) },
    count=10,
  )
}

///|
test "encode-mono-square-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Square,
    bench_rate,
    1,
    160000,
  )
  b.bench(
    name="encode-mono-square-10s",
    fn() { let _ = try! @encode.encode_metadata(pcm, options=bench_options()) },
    count=10,
  )
}

///|
test "resample-44100-stereo-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(@fixtures.Waveform::Tone, 44100, 2, 441000)
  b.bench(
    name="resample-44100-stereo-10s",
    fn() {
      let _ = try! @resample.resample(pcm, bench_rate, options={
        quality: @resample.ResampleQuality::Balanced,
        channels: 1,
      })
    },
    count=5,
  )
}

///|
test "resample-48000-stereo-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(@fixtures.Waveform::Tone, 48000, 2, 480000)
  b.bench(
    name="resample-48000-stereo-10s",
    fn() {
      let _ = try! @resample.resample(pcm, bench_rate, options={
        quality: @resample.ResampleQuality::Balanced,
        channels: 1,
      })
    },
    count=5,
  )
}

///|
test "wav-encode-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    160000,
  )
  b.bench(
    name="wav-encode-10s",
    fn() { let _ = try! @wav.wav_encode(pcm) },
    count=10,
  )
}

///|
test "wav-decode-10s" (b : @bench.T) {
  let pcm = @fixtures.waveform_pcm(
    @fixtures.Waveform::Tone,
    bench_rate,
    1,
    160000,
  )
  let bytes = try! @wav.wav_encode(pcm)
  b.bench(
    name="wav-decode-10s",
    fn() { let _ = try! @wav.wav_decode(bytes) },
    count=10,
  )
}
