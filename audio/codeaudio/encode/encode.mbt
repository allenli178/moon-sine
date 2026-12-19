// CodeAudio 编码链路：PCM → 分析 MDCT → 段/行增益 → q9 量化 →
// run 选择 → 频带噪声包络 → metadata/SVG。
// 分析端的 2/N 缩放与 M1 解码器（官方 JS 的合成路径，无额外归一化）互为逆变换。

///|
pub(all) struct EncodeOptions {
  sample_rate : Int32
  hop : Int32
  q_levels : Int32
  noise : @profile.NoiseMode
  max_run : Int32
  max_coefficients_per_frame : Int32
  gain_step_db : Double
  apply_peak_limit : Bool
}

///|
pub fn EncodeOptions::default() -> EncodeOptions {
  {
    sample_rate: 16000,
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
let noise_gain : Double = 0.5

///|
priv struct EncRun {
  start : Int32
  coeffs : Array[Int32]
}

///|
priv struct EncSpan {
  mut start : Int32
  mut end : Int32
}

///|
fn validate_options(
  pcm : @pcm.Pcm,
  options : EncodeOptions,
) -> @profile.Profile raise @ca_error.CodeAudioError {
  if !@profile.is_allowed_rate(options.sample_rate) {
    raise @ca_error.CodeAudioError::InvalidSampleRate(options.sample_rate)
  }
  if !@profile.is_allowed_hop(options.hop) {
    raise @ca_error.CodeAudioError::InvalidHop(options.hop)
  }
  if options.q_levels != 9 {
    raise @ca_error.CodeAudioError::UnsupportedQuantizer(options.q_levels)
  }
  match options.noise {
    @profile.NoiseMode::LegacyBg => ()
    @profile.NoiseMode::None =>
      raise @ca_error.CodeAudioError::UnsupportedProfile(
        "noise mode none is not supported by the profile grammar",
      )
  }
  if options.max_run < 1 || options.max_run > 16 {
    raise @ca_error.CodeAudioError::InvalidOption(
      "max_run must be within [1, 16]: \{options.max_run}",
    )
  }
  if options.max_coefficients_per_frame < 1 ||
    options.max_coefficients_per_frame > options.hop {
    raise @ca_error.CodeAudioError::InvalidOption(
      "max_coefficients_per_frame must be within [1, hop]: \{options.max_coefficients_per_frame}",
    )
  }
  if !(options.gain_step_db > 0.0) {
    raise @ca_error.CodeAudioError::InvalidOption(
      "gain_step_db must be positive",
    )
  }
  if pcm.sample_rate != options.sample_rate {
    raise @ca_error.CodeAudioError::InvalidOption(
      "PCM sample rate \{pcm.sample_rate} does not match encode target \{options.sample_rate}; resample first",
    )
  }
  if pcm.frames() > 1_440_000 {
    raise @ca_error.CodeAudioError::InvalidOption(
      "PCM has \{pcm.frames()} samples; the format allows at most 1440000",
    )
  }
  {
    rate: options.sample_rate,
    hop: options.hop,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
  }
}

///|
fn mono_samples(pcm : @pcm.Pcm) -> Array[Double] {
  let out : Array[Double] = []
  if pcm.channels == 1 {
    for sample in pcm.samples {
      out.push(sample.to_double())
    }
  } else {
    for frame in 0..<pcm.frames() {
      let left = pcm.samples[frame * 2].to_double()
      let right = pcm.samples[frame * 2 + 1].to_double()
      out.push((left + right) / 2.0)
    }
  }
  out
}

///|
/// 一帧分析 MDCT（含正弦窗与 2/N 缩放），余弦按解码端相同的递推生成。
/// 这是 O(N²) 参考实现，只用于白盒对拍与基准对照；生产路径走 analyze_frame_fft。
fn analyze_frame(
  signal : FixedArray[Double],
  offset : Int32,
  window : FixedArray[Double],
  hop : Int32,
) -> FixedArray[Double] {
  let spectrum = FixedArray::make(hop, 0.0)
  let scale = 2.0 / hop.to_double()
  for k in 0..<hop {
    let omega = @math.PI * (k.to_double() + 0.5) / hop.to_double()
    let step = 2.0 * @math.cos(omega)
    let mut current = @math.cos(omega * (0.5 + hop.to_double() / 2.0))
    let mut next = @math.cos(omega * (1.5 + hop.to_double() / 2.0))
    let mut sum = 0.0
    for j in 0..<(2 * hop) {
      sum = sum + current * window[j] * signal[offset + j]
      let later = step * next - current
      current = next
      next = later
    }
    spectrum[k] = sum * scale
  }
  spectrum
}

///|
/// FFT 版分析 MDCT：加窗后做一次 2N 点变换，再乘 2/N。与 analyze_frame
/// 只在浮点求和顺序上不同（1e-12 量级），量化后的输出保持稳定。
fn analyze_frame_fft(
  signal : FixedArray[Double],
  offset : Int32,
  window : FixedArray[Double],
  plan : @dsp.MdctPlan,
) -> FixedArray[Double] {
  let hop = plan.hop
  let width = 2 * hop
  let block = FixedArray::make(width, 0.0)
  for j in 0..<width {
    block[j] = window[j] * signal[offset + j]
  }
  let spectrum = plan.forward(block)
  let scale = 2.0 / hop.to_double()
  for k in 0..<hop {
    spectrum[k] = spectrum[k] * scale
  }
  spectrum
}

///|
fn frame_peak(spectrum : FixedArray[Double]) -> Double {
  let mut peak = 0.0
  for value in spectrum {
    let magnitude = value.abs()
    if magnitude > peak {
      peak = magnitude
    }
  }
  peak
}

///|
fn ceil_to_step(value : Double, step : Double) -> Double {
  @math.ceil(value / step) * step
}

///|
/// 给定行增益时的系数域平方误差（用于在 1 dB 网格上挑选最佳增益）。
fn quantization_error(spectrum : FixedArray[Double], gain : Int32) -> Double {
  let amplitude = @quant.db_to_amplitude(gain.to_double())
  let levels = FixedArray::make(10, 0.0)
  for q in 1..<10 {
    let normalized = q.to_double() / 9.0
    levels[q] = amplitude * normalized * normalized
  }
  let mut error = 0.0
  for value in spectrum {
    let magnitude = value.abs()
    let rounded = (9.0 * (magnitude / amplitude).sqrt()).round().to_int()
    let code = if rounded > 9 { 9 } else if rounded < 0 { 0 } else { rounded }
    let difference = magnitude - levels[code]
    error = error + difference * difference
  }
  error
}

///|
/// 行增益只接受整数 dB，因此围绕峰值向上取整的结果做一次 ±4 dB 搜索，
/// 取系数域误差最小的整数增益（必要时允许最高位系数被削到 q=9）。
fn best_row_gain(spectrum : FixedArray[Double], step : Double) -> Int32 {
  let peak = frame_peak(spectrum)
  if peak <= 1.0e-9 {
    return -90
  }
  let base = 20.0 * @math.log10(peak)
  let center = @math.ceil(ceil_to_step(base, step)).to_int()
  let mut best = center
  let mut best_error = -1.0
  for index in 0..<9 {
    let gain = center + index - 4
    if gain < -200 || gain > 60 {
      continue
    }
    let error = quantization_error(spectrum, gain)
    if best_error < 0.0 || error < best_error {
      best_error = error
      best = gain
    }
  }
  best
}

///|
fn legal_span(profile : @profile.Profile, start : Int32, end : Int32) -> Bool {
  if start < 0 || end <= start || end > profile.hop {
    return false
  }
  end <= profile.next_bin_edge(start)
}

///|
fn select_runs(
  codes : FixedArray[Int32],
  spectrum : FixedArray[Double],
  profile : @profile.Profile,
  max_run : Int32,
  budget : Int32,
) -> Array[EncRun] {
  let hop = codes.length()
  let candidates : Array[Int32] = []
  for k in 0..<hop {
    if codes[k] != 0 {
      candidates.push(k)
    }
  }
  candidates.sort_by(fn(a, b) {
    let left = spectrum[a].abs()
    let right = spectrum[b].abs()
    if left > right {
      -1
    } else if left < right {
      1
    } else {
      a - b
    }
  })
  let spans : Array[EncSpan] = []
  let mut used = 0
  for k in candidates {
    if used >= budget {
      break
    }
    spans.sort_by(fn(a, b) { a.start - b.start })
    let mut left = -1
    let mut right = -1
    for i in 0..<spans.length() {
      if spans[i].end == k {
        left = i
      }
      if spans[i].start == k + 1 {
        right = i
      }
    }
    let mut merged = false
    if left >= 0 && right >= 0 {
      let start = spans[left].start
      let end = spans[right].end
      if end - start <= max_run && legal_span(profile, start, end) {
        spans[left].end = end
        let _ = spans.remove(right)
        used = used + 1
        merged = true
      }
    } else if left >= 0 {
      if spans[left].end - spans[left].start < max_run &&
        legal_span(profile, spans[left].start, k + 1) {
        spans[left].end = k + 1
        used = used + 1
        merged = true
      }
    } else if right >= 0 {
      if spans[right].end - spans[right].start < max_run &&
        legal_span(profile, k, spans[right].end) {
        spans[right].start = k
        used = used + 1
        merged = true
      }
    }
    if merged {
      continue
    }
    if spans.length() >= 8 {
      continue
    }
    spans.push({ start: k, end: k + 1, })
    used = used + 1
  }
  spans.sort_by(fn(a, b) { a.start - b.start })
  let runs : Array[EncRun] = []
  for span in spans {
    let coeffs : Array[Int32] = []
    for k in span.start..<span.end {
      coeffs.push(codes[k])
    }
    runs.push({ start: span.start, coeffs, })
  }
  runs
}

///|
fn format_bins(runs : Array[EncRun]) -> String {
  let builder = StringBuilder()
  for index in 0..<runs.length() {
    if index > 0 {
      builder.write_string(" ")
    }
    builder.write_string("\{runs[index].start}:")
    for offset in 0..<runs[index].coeffs.length() {
      if offset > 0 {
        builder.write_string(",")
      }
      builder.write_string("\{runs[index].coeffs[offset]}")
    }
  }
  builder.to_string()
}

///|
fn noise_db(rms : Double) -> Int32 {
  if rms <= 0.0 {
    return -120
  }
  let db = 20.0 * @math.log10(rms / noise_gain)
  let clamped = if db < -120.0 { -120.0 } else if db > 10.0 { 10.0 } else { db }
  clamped.round().to_int()
}

///|
/// 每段的噪声 knots：16 帧一个能量均值，末尾补上最后一帧。
fn band_knots(
  frame_rms : Array[FixedArray[Double]],
  band : Int32,
  frames : Int32,
) -> Array[(Int32, Int32)] {
  let knot_frames : Array[Int32] = [0]
  let mut next = 16
  while next <= frames {
    knot_frames.push(next)
    next = next + 16
  }
  if knot_frames[knot_frames.length() - 1] != frames {
    knot_frames.push(frames)
  }
  let knots : Array[(Int32, Int32)] = []
  for index in 0..<knot_frames.length() {
    let start = knot_frames[index]
    let end = if index + 1 < knot_frames.length() {
      knot_frames[index + 1]
    } else {
      frame_rms.length()
    }
    let mut energy = 0.0
    let mut count = 0
    for frame in start..<end {
      let value = frame_rms[frame][band]
      energy = energy + value * value
      count = count + 1
    }
    let rms = if count == 0 { 0.0 } else { (energy / count.to_double()).sqrt() }
    knots.push((start, noise_db(rms)))
  }
  knots
}

///|
fn build_metadata(
  profile : @profile.Profile,
  samples : Int32,
  frames : Int32,
  apply_peak_limit : Bool,
  segment_gains : Array[Int32],
  row_gains : FixedArray[Int32],
  row_runs : Array[Array[EncRun]],
  frame_rms : Array[FixedArray[Double]],
) -> String raise @ca_error.CodeAudioError {
  let rate = profile.rate
  let hop = profile.hop
  let digits = time_digits(hop, rate)
  let builder = StringBuilder()
  builder.write_string("<audio xmlns=\"urn:audio-mdct\" profile=\"")
  builder.write_string(profile.to_string())
  builder.write_string("\" rate=\"\{rate}\" samples=\"\{samples}\" duration=\"")
  builder.write_string(format_duration(samples, rate))
  builder.write_string("\" noiseGain=\"\{noise_gain}\" peak=\"")
  builder.write_string(if apply_peak_limit { "0.99" } else { "0" })
  builder.write_string("\"><g id=\"mdct-main\">")
  for segment in 0..<segment_gains.length() {
    let start = segment * 16
    builder.write_string(
      "<g at=\"\{format_time(start, hop, rate, digits)}\" gainDb=\"\{segment_gains[segment]}\">",
    )
    let end = if start + 16 < frames + 1 { start + 16 } else { frames + 1 }
    for frame in start..<end {
      if row_runs[frame].length() == 0 {
        continue
      }
      let offset = row_gains[frame] - segment_gains[segment]
      builder.write_string(
        "<cosine at=\"\{format_time(frame, hop, rate, digits)}\" gainOffsetDb=\"\{offset}\" bins=\"\{format_bins(row_runs[frame])}\"/>",
      )
    }
    builder.write_string("</g>")
  }
  builder.write_string("</g><g id=\"stochastic-background\">")
  let edges = profile.band_edges_bin()
  for band in 0..<11 {
    builder.write_string(
      "<band lo=\"\{edges[band]}\" hi=\"\{edges[band + 1]}\" knots=\"",
    )
    let knots = band_knots(frame_rms, band, frames)
    for index in 0..<knots.length() {
      if index > 0 {
        builder.write_string(" ")
      }
      builder.write_string(
        "\{format_time(knots[index].0, hop, rate, digits)}:\{knots[index].1}",
      )
    }
    builder.write_string("\"/>")
  }
  builder.write_string("</g></audio>")
  builder.to_string()
}

///|
pub fn encode_metadata(
  pcm : @pcm.Pcm,
  options~ : EncodeOptions = EncodeOptions::default(),
) -> String raise @ca_error.CodeAudioError {
  let profile = validate_options(pcm, options)
  let hop = options.hop
  let mono = mono_samples(pcm)
  let samples = mono.length()
  let frames = (samples + hop - 1) / hop
  let analysis_frames = frames + 1
  let signal = FixedArray::make(frames * hop + 2 * hop, 0.0)
  for i in 0..<samples {
    signal[hop + i] = mono[i]
  }
  let window = @dsp.sine_window(2 * hop)
  let plan = @dsp.MdctPlan::new(hop)
  let spectra : Array[FixedArray[Double]] = []
  for frame in 0..<analysis_frames {
    spectra.push(analyze_frame_fft(signal, frame * hop, window, plan))
  }
  let segment_count = (analysis_frames + 15) / 16
  let segment_gains : Array[Int32] = []
  let row_gains : FixedArray[Int32] = FixedArray::make(analysis_frames, -200)
  for segment in 0..<segment_count {
    let start = segment * 16
    let end = if start + 16 < analysis_frames {
      start + 16
    } else {
      analysis_frames
    }
    for frame in start..<end {
      row_gains[frame] = best_row_gain(spectra[frame], options.gain_step_db)
    }
    segment_gains.push(row_gains[start])
  }
  let row_runs : Array[Array[EncRun]] = []
  let frame_rms : Array[FixedArray[Double]] = []
  let edges = profile.band_edges_bin()
  for frame in 0..<analysis_frames {
    let spectrum = spectra[frame]
    let codes = FixedArray::make(hop, 0)
    for k in 0..<hop {
      codes[k] = @quant.quantize(spectrum[k], row_gains[frame])
    }
    row_runs.push(
      select_runs(
        codes,
        spectrum,
        profile,
        options.max_run,
        options.max_coefficients_per_frame,
      ),
    )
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
    frame_rms.push(rms)
  }
  build_metadata(
    profile,
    samples,
    frames,
    options.apply_peak_limit,
    segment_gains,
    row_gains,
    row_runs,
    frame_rms,
  )
}

///|
pub fn inject_metadata(
  svg : String,
  payload : String,
) -> String raise @ca_error.CodeAudioError {
  if payload.contains("]]>") {
    raise @ca_error.CodeAudioError::SelfCheckFailed(
      "metadata payload contains the CDATA terminator ]]>",
    )
  }
  let wrapped = "<![CDATA[<svg xmlns=\"http://www.w3.org/2000/svg\"><metadata>" +
    payload +
    "</metadata></svg>]]>"
  match svg.find("<metadata") {
    Some(index) => {
      let open_end = match svg[index:].find(">") {
        Some(offset) => index + offset
        None =>
          raise @ca_error.CodeAudioError::SelfCheckFailed(
            "unterminated <metadata> tag in template",
          )
      }
      if open_end > index && svg[open_end - 1] == '/' {
        let prefix = svg[0:index].to_owned()
        let suffix = svg[open_end + 1:].to_owned()
        return prefix + "<metadata>" + wrapped + "</metadata>" + suffix
      }
      let body_start = open_end + 1
      let close_offset = match svg[body_start:].find("</metadata>") {
        Some(offset) => body_start + offset
        None =>
          raise @ca_error.CodeAudioError::SelfCheckFailed(
            "missing </metadata> in template",
          )
      }
      let prefix = svg[0:body_start].to_owned()
      let suffix = svg[close_offset:].to_owned()
      prefix + wrapped + suffix
    }
    None => {
      let close_offset = match svg.find("</svg>") {
        Some(offset) => offset
        None =>
          raise @ca_error.CodeAudioError::SelfCheckFailed(
            "template is not an SVG document (missing </svg>)",
          )
      }
      let prefix = svg[0:close_offset].to_owned()
      let suffix = svg[close_offset:].to_owned()
      prefix + "<metadata>" + wrapped + "</metadata>" + suffix
    }
  }
}

///|
pub fn encode_svg(
  pcm : @pcm.Pcm,
  template : String,
  options~ : EncodeOptions = EncodeOptions::default(),
) -> String raise @ca_error.CodeAudioError {
  let payload = encode_metadata(pcm, options~)
  inject_metadata(template, payload)
}
