// CodeAudio 解码链路：SVG/XML → IR → 校验 → 反量化与 legacybg 噪声 →
// IMDCT + OLA → f32 PCM。数值路径逐行对齐官方 JS 解码器。

///|
pub using @ca_error {type CodeAudioError, type Severity, type Diagnostic}

///|
pub let audio_namespace : String = "urn:audio-mdct"

///|
/// IMDCT/OLA 的合成路径。
/// - `BitExact`：逐 bin 回写 f32（与官方 JS 的 `Math.fround` 逐位一致），O(N²)。
/// - `Fast`：FFT-MDCT，O(N log N)，与 JS 的差异只剩参考实现自身的 f32
///   累加噪声（实测 max_abs ≤ 1.4e-6，见 docs/benchmark.md 第 0 节）。
pub(all) enum SynthesisMode {
  BitExact
  Fast
}

///|
pub(all) struct DecodeOptions {
  strict : Bool
  apply_peak_limit : Bool
  max_metadata_bytes : Int32
  synthesis : SynthesisMode
}

///|
pub fn DecodeOptions::default() -> DecodeOptions {
  {
    strict: true,
    apply_peak_limit: true,
    max_metadata_bytes: 8 * 1024 * 1024,
    synthesis: SynthesisMode::BitExact,
  }
}

///|
priv struct ParsedTrack {
  meta : @model.StreamMeta
  bins : FixedArray[Int32]
  gains : FixedArray[Int32]
  frame_count : Int32
  mut noise_values : Array[FixedArray[Double]]
  mut explicit_coefficients : Int32
  mut noise_bins : Int32
}

///|
fn malformed(
  element : @xml.XmlElement,
  detail : String,
) -> @ca_error.CodeAudioError {
  @ca_error.CodeAudioError::MalformedMetadata(
    "line \{element.line}, column \{element.column}: \{detail}",
  )
}

///|
fn require_attr(
  element : @xml.XmlElement,
  name : String,
) -> String raise @ca_error.CodeAudioError {
  match element.attr(name) {
    Some(value) => value
    None => raise @ca_error.CodeAudioError::MissingField(name)
  }
}

///|
fn parse_integer(
  text : String,
  element : @xml.XmlElement,
  name : String,
) -> Int32 raise @ca_error.CodeAudioError {
  match @profile.parse_decimal(text) {
    Some(value) => value
    None =>
      raise malformed(element, "\{name} is not a strict integer: '\{text}'")
  }
}

///|
fn int_attr(
  element : @xml.XmlElement,
  name : String,
  min : Int32,
  max : Int32,
) -> Int32 raise @ca_error.CodeAudioError {
  let value = parse_integer(require_attr(element, name), element, name)
  if value < min || value > max {
    raise malformed(element, "\{name} is outside [\{min}, \{max}]: \{value}")
  }
  value
}

///|
fn parse_unsigned_digits(
  text : StringView,
  element : @xml.XmlElement,
  name : String,
) -> Int32 raise @ca_error.CodeAudioError {
  if text.length() == 0 {
    raise malformed(element, "\{name} is empty")
  }
  if text[0] == '0' && text.length() > 1 {
    raise malformed(element, "\{name} has a leading zero: '\{text}'")
  }
  let mut value = 0
  for i in 0..<text.length() {
    let unit = text[i]
    if unit < '0' || unit > '9' {
      raise malformed(element, "\{name} is not an integer: '\{text}'")
    }
    value = value * 10 + (unit.to_int() - '0'.to_int())
  }
  value
}

///|
fn parse_digits(
  text : StringView,
  element : @xml.XmlElement,
  name : String,
) -> Int32 raise @ca_error.CodeAudioError {
  if text.length() == 0 {
    raise malformed(element, "\{name} is empty")
  }
  let mut value = 0
  for i in 0..<text.length() {
    let unit = text[i]
    if unit < '0' || unit > '9' {
      raise malformed(element, "\{name} is not an integer: '\{text}'")
    }
    value = value * 10 + (unit.to_int() - '0'.to_int())
  }
  value
}

///|
fn parse_timestamp(
  element : @xml.XmlElement,
  attribute : String,
  rate : Int32,
  hop : Int32,
  frame_count : Int32,
) -> Int32 raise @ca_error.CodeAudioError {
  let value = require_attr(element, attribute)
  if !value.has_suffix("s") {
    raise malformed(element, "\{attribute} must end with 's': '\{value}'")
  }
  let body = value[0:value.length() - 1].to_owned()
  let (whole_text, fraction_text) = match body.split_once(".") {
    Some(parts) => parts
    None => (body[:], ""[:])
  }
  let whole = parse_unsigned_digits(whole_text, element, attribute)
  let mut fraction = 0
  let mut digits = 0
  if body.contains(".") {
    if fraction_text.length() == 0 || fraction_text.length() > 7 {
      raise malformed(
        element,
        "\{attribute} has an invalid fraction: '\{value}'",
      )
    }
    digits = fraction_text.length()
    fraction = parse_digits(fraction_text, element, attribute)
  }
  let mut divisor = 1L
  for _ in 0..<digits {
    divisor = divisor * 10L
  }
  let numerator = (whole.to_int64() * divisor + fraction.to_int64()) *
    rate.to_int64()
  let step = divisor * hop.to_int64()
  if numerator % step != 0L {
    raise malformed(element, "\{attribute} is not on the hop grid: '\{value}'")
  }
  let frame = numerator / step
  if frame >= frame_count.to_int64() {
    raise @ca_error.CodeAudioError::FrameCountMismatch(
      frame_count,
      frame.to_int() + 1,
    )
  }
  frame.to_int()
}

///|
fn validate_duration(
  element : @xml.XmlElement,
  rate : Int32,
  samples : Int32,
) -> Unit raise @ca_error.CodeAudioError {
  let value = require_attr(element, "duration")
  if !value.has_suffix("s") {
    raise malformed(element, "duration must end with 's': '\{value}'")
  }
  let body = value[0:value.length() - 1].to_owned()
  let parts : Array[StringView] = body.split(".").collect()
  if parts.length() == 0 || parts.length() > 2 {
    raise malformed(element, "duration has an invalid format: '\{value}'")
  }
  let whole = parse_unsigned_digits(parts[0], element, "duration")
  let mut digits = 0
  if parts.length() == 2 {
    if parts[1].length() == 0 {
      raise malformed(element, "duration has an empty fraction: '\{value}'")
    }
    digits = parts[1].length()
    let _ = parse_digits(parts[1], element, "duration")
  }
  let seconds = @string.parse_double(body) catch {
    _ => raise malformed(element, "duration is not a number: '\{value}'")
  }
  let _ = whole
  let _ = digits
  if !seconds.is_finite() || seconds < 0.0 {
    raise malformed(element, "duration is not finite: '\{value}'")
  }
  let computed = seconds * rate.to_double()
  if (computed - samples.to_double()).abs() > 0.002 {
    raise @ca_error.CodeAudioError::SampleCountMismatch(
      samples,
      computed.round().to_int(),
    )
  }
}

///|
fn parse_number_attr(
  element : @xml.XmlElement,
  name : String,
  min : Double,
  max : Double,
) -> Double raise @ca_error.CodeAudioError {
  let value = require_attr(element, name)
  let number = @string.parse_double(value) catch {
    _ => raise malformed(element, "\{name} is not a number: '\{value}'")
  }
  if !number.is_finite() || number < min || number > max {
    raise malformed(element, "\{name} is outside [\{min}, \{max}]: \{value}")
  }
  number
}

///|
fn parse_bins(
  row : @xml.XmlElement,
  track : ParsedTrack,
  hop : Int32,
  frame : Int32,
  profile : @profile.Profile,
) -> Array[@model.Run] raise @ca_error.CodeAudioError {
  let runs : Array[@model.Run] = []
  let text = require_attr(row, "bins")
  let chunks : Array[StringView] = text.split(" ").collect()
  let mut next_bin = 0
  for chunk in chunks {
    if chunk.length() == 0 {
      raise malformed(row, "bins contains an empty run")
    }
    let (index_text, values_text) = match chunk.to_owned().split_once(":") {
      Some(parts) => parts
      None => raise malformed(row, "bin run is missing ':': '\{chunk}'")
    }
    let first = parse_unsigned_digits(index_text, row, "bins index")
    if first < next_bin {
      raise @ca_error.CodeAudioError::BinOutOfRange(first)
    }
    if first >= hop {
      raise @ca_error.CodeAudioError::BinOutOfRange(first)
    }
    let values : Array[StringView] = values_text.split(",").collect()
    if values.length() > 16 {
      raise @ca_error.CodeAudioError::RunTooLong(values.length())
    }
    if values.length() == 0 {
      raise malformed(row, "bin run has no coefficients")
    }
    next_bin = first + values.length()
    if next_bin > hop {
      raise @ca_error.CodeAudioError::RunOutOfBounds(first, values.length())
    }
    if next_bin > profile.next_bin_edge(first) {
      raise @ca_error.CodeAudioError::RunCrossesBoundary(first, values.length())
    }
    let coeffs : Array[Int32] = []
    for offset in 0..<values.length() {
      let code = parse_integer(
        values[offset].to_owned(),
        row,
        "quantized coefficient",
      )
      if code < -9 || code > 9 {
        raise @ca_error.CodeAudioError::InvalidQuantCode(code)
      }
      track.bins[frame * hop + first + offset] = code
      track.explicit_coefficients = track.explicit_coefficients + 1
      coeffs.push(code)
    }
    runs.push({ start: first, coeffs, })
  }
  runs
}

///|
fn parse_main_layer(
  main : @xml.XmlElement,
  track : ParsedTrack,
  profile : @profile.Profile,
) -> Array[@model.Segment] raise @ca_error.CodeAudioError {
  let segments : Array[@model.Segment] = []
  let mut prior_start = -1
  let mut prior_frame = -1
  let mut segment_index = 0
  let hop = profile.hop
  for segment in main.element_children() {
    if segment.name != "g" || segment.ns != audio_namespace {
      raise malformed(segment, "expected a <g> segment in mdct-main")
    }
    let start = parse_timestamp(
      segment,
      "at",
      profile.rate,
      hop,
      track.frame_count,
    )
    let base = int_attr(segment, "gainDb", -200, 60)
    if start % 16 != 0 || start <= prior_start {
      raise malformed(
        segment, "segments must start on a 16-frame boundary and increase",
      )
    }
    prior_start = start
    let rows : Array[@model.Row] = []
    for row in segment.element_children() {
      if row.name != "cosine" || row.ns != audio_namespace {
        raise malformed(row, "expected a <cosine> row")
      }
      let frame = parse_timestamp(
        row,
        "at",
        profile.rate,
        hop,
        track.frame_count,
      )
      if frame < start || frame >= start + 16 || frame <= prior_frame {
        raise malformed(
          row, "cosine rows must lie inside their segment and increase",
        )
      }
      prior_frame = frame
      let offset = int_attr(row, "gainOffsetDb", -260, 260)
      let gain = base + offset
      if gain < -200 || gain > 60 {
        raise malformed(row, "combined gain is outside [-200, 60]: \{gain}")
      }
      track.gains[frame] = gain
      let runs = parse_bins(row, track, hop, frame, profile)
      rows.push({ frame, gain_offset_db: offset, runs, })
    }
    segments.push({ index: segment_index, gain_db: base, rows, })
    segment_index = segment_index + 1
  }
  segments
}

///|
fn parse_background_layer(
  background : @xml.XmlElement,
  profile : @profile.Profile,
  frame_count : Int32,
) -> (@model.NoiseModel, Array[FixedArray[Double]]) raise @ca_error.CodeAudioError {
  let bands = background.element_children()
  let edges = profile.band_edges_bin()
  if bands.length() != 11 {
    raise malformed(background, "expected exactly 11 <band> elements")
  }
  let noise_bands : Array[@model.NoiseBand] = []
  let values : Array[FixedArray[Double]] = []
  for index in 0..<11 {
    let band = bands[index]
    if band.name != "band" || band.ns != audio_namespace {
      raise malformed(band, "expected a <band> element")
    }
    let lo = int_attr(band, "lo", 0, profile.hop)
    let hi = int_attr(band, "hi", 0, profile.hop)
    if lo != edges[index] || hi != edges[index + 1] {
      raise malformed(
        band,
        "band edges do not match the profile: [\{lo}, \{hi}) vs [\{edges[index]}, \{edges[index + 1]})",
      )
    }
    let text = require_attr(band, "knots")
    let chunks : Array[StringView] = text.split(" ").collect()
    let knots : Array[@model.NoiseKnot] = []
    let mut prior = -1
    for chunk in chunks {
      if chunk.length() == 0 {
        raise malformed(band, "knots contains an empty entry")
      }
      let (at_text, db_text) = match chunk.to_owned().split_once(":") {
        Some(parts) => parts
        None => raise malformed(band, "knot is missing ':': '\{chunk}'")
      }
      if db_text.contains(":") {
        raise malformed(band, "knot has more than one ':': '\{chunk}'")
      }
      let at = parse_time_value(at_text, band, profile, frame_count)
      if at <= prior {
        raise malformed(band, "knot timestamps must increase")
      }
      prior = at
      let db = parse_integer(db_text.to_owned(), band, "knot dB")
      if db < -120 || db > 10 {
        raise malformed(band, "knot dB is outside [-120, 10]: \{db}")
      }
      knots.push({ frame: at, db: db.to_double(), })
    }
    if knots.length() < 2 ||
      knots[0].frame != 0 ||
      knots[knots.length() - 1].frame != frame_count - 1 {
      raise malformed(band, "band knots must span frames 0..\{frame_count - 1}")
    }
    let interpolated = FixedArray::make(frame_count, 0.0)
    let mut k = 0
    for frame in 0..<frame_count {
      while k < knots.length() - 2 && frame > knots[k + 1].frame {
        k = k + 1
      }
      let start = knots[k].frame
      let low = knots[k].db
      let end = knots[k + 1].frame
      let high = knots[k + 1].db
      interpolated[frame] = low +
        (high - low) * (frame - start).to_double() / (end - start).to_double()
    }
    values.push(interpolated)
    noise_bands.push({ lo, hi, knots, })
  }
  ({ bands: noise_bands, }, values)
}

///|
fn parse_time_value(
  text : StringView,
  element : @xml.XmlElement,
  profile : @profile.Profile,
  frame_count : Int32,
) -> Int32 raise @ca_error.CodeAudioError {
  let value = text.to_owned()
  let synthetic : @xml.XmlElement = {
    name: element.name,
    ns: element.ns,
    attrs: [("at", value)],
    children: [],
    line: element.line,
    column: element.column,
  }
  parse_timestamp(synthetic, "at", profile.rate, profile.hop, frame_count)
}

///|
fn parse_audio_element(
  element : @xml.XmlElement,
) -> ParsedTrack raise @ca_error.CodeAudioError {
  if element.name != "audio" || element.ns != audio_namespace {
    raise malformed(
      element, "expected an <audio xmlns=\"urn:audio-mdct\"> element",
    )
  }
  let profile_text = require_attr(element, "profile")
  let profile = @profile.Profile::parse(profile_text)
  let rate = int_attr(element, "rate", 8000, 48000)
  if rate != profile.rate || !@profile.is_allowed_rate(rate) {
    raise @ca_error.CodeAudioError::InvalidSampleRate(rate)
  }
  let samples = int_attr(element, "samples", 1, 1_440_000)
  validate_duration(element, rate, samples)
  let noise_gain = parse_number_attr(element, "noiseGain", 0.0, 2.0)
  let peak_limit = parse_number_attr(element, "peak", 0.0, 1.0)
  if peak_limit != 0.0 && peak_limit != 0.99 {
    raise malformed(element, "peak must be 0 or 0.99: \{peak_limit}")
  }
  let children = element.element_children()
  if children.length() != 2 ||
    children[0].name != "g" ||
    children[0].ns != audio_namespace ||
    children[0].attr("id") != Some("mdct-main") ||
    children[1].name != "g" ||
    children[1].ns != audio_namespace ||
    children[1].attr("id") != Some("stochastic-background") {
    raise malformed(
      element, "expected exactly <g id=\"mdct-main\"> and <g id=\"stochastic-background\">",
    )
  }
  let frame_count = profile.synthesis_frames(samples)
  let hop = profile.hop
  let track : ParsedTrack = {
    meta: {
      profile,
      sample_rate: rate,
      hop,
      samples,
      noise_gain,
      peak_limit,
      segments: [],
      noise: { bands: [], },
    },
    bins: FixedArray::make(frame_count * hop, 0),
    gains: FixedArray::make(frame_count, 0),
    frame_count,
    noise_values: [],
    explicit_coefficients: 0,
    noise_bins: 0,
  }
  let segments = parse_main_layer(children[0], track, profile)
  let (noise, noise_values) = parse_background_layer(
    children[1],
    profile,
    frame_count,
  )
  track.meta.segments = segments
  track.meta.noise = noise
  track.noise_values = noise_values
  let edges = profile.band_edges_bin()
  let mut noise_bins = 0
  for frame in 0..<frame_count {
    for band in 0..<11 {
      for k in edges[band]..<edges[band + 1] {
        if track.bins[frame * hop + k] == 0 {
          noise_bins = noise_bins + 1
        }
      }
    }
  }
  track.noise_bins = noise_bins
  track
}

///|
fn build_info(track : ParsedTrack) -> @model.StreamInfo {
  let profile = track.meta.profile
  {
    profile: profile.to_string(),
    sample_rate: track.meta.sample_rate,
    hop: track.meta.hop,
    frames: profile.declared_frames(track.meta.samples),
    segments: track.meta.segments.length(),
    samples: track.meta.samples,
    explicit_coefficients: track.explicit_coefficients,
    noise_bins: track.noise_bins,
    band_edges_hz: profile.band_edges_hz(),
  }
}

///|
/// 反量化一帧：显式系数走 q9 反量化，未编码 bin 由 legacybg 噪声填充。
/// 逐 bin 顺序与官方 JS 完全一致（随机数消耗顺序决定输出）。
fn frame_amplitudes(
  track : ParsedTrack,
  frame : Int32,
  edges : Array[Int32],
  generator : @noise.NoiseGen,
  amplitudes : FixedArray[Double],
) -> Unit {
  let hop = track.meta.hop
  let offset = frame * hop
  let gain = track.gains[frame]
  let scale = @quant.db_to_amplitude(gain.to_double())
  for k in 0..<hop {
    let code = track.bins[offset + k]
    if code == 0 {
      amplitudes[k] = 0.0
    } else {
      let sign = if code > 0 { 1.0 } else { -1.0 }
      amplitudes[k] = sign *
        scale *
        @math.pow(code.abs().to_double() / 9.0, 2.0)
    }
  }
  for band in 0..<11 {
    let db = track.noise_values[band][frame]
    let amplitude = @noise.noise_amplitude(track.meta.noise_gain, db)
    for k in edges[band]..<edges[band + 1] {
      if track.bins[offset + k] != 0 {
        continue
      }
      amplitudes[k] = amplitude * generator.next()
    }
  }
}

///|
fn synthesize(
  track : ParsedTrack,
  options : DecodeOptions,
) -> @model.DecodedAudio raise @ca_error.CodeAudioError {
  let meta = track.meta
  let hop = meta.hop
  let length = meta.samples
  let frame_count = track.frame_count
  let edges = meta.profile.band_edges_bin()
  let plan = match options.synthesis {
    SynthesisMode::Fast => Some(@dsp.MdctPlan::new(hop))
    SynthesisMode::BitExact => None
  }
  let factor = match plan {
    Some(_) => None
    None => if hop <= 1024 { Some(@dsp.mdct_basis(hop)) } else { None }
  }
  let window = @dsp.sine_window(2 * hop)
  let mix : FixedArray[Float] = FixedArray::make(length + 3 * hop, 0.0)
  let amplitudes : FixedArray[Double] = FixedArray::make(hop, 0.0)
  let generator = @noise.NoiseGen::new()
  for frame in 0..<frame_count {
    let offset = frame * hop
    frame_amplitudes(track, frame, edges, generator, amplitudes)
    match plan {
      Some(fast) =>
        @dsp.overlap_add_frame_fft(mix, offset, amplitudes, fast, window)
      None =>
        match factor {
          Some(bases) => @dsp.overlap_add_frame(mix, offset, amplitudes, bases)
          None =>
            @dsp.overlap_add_frame_streaming(mix, offset, amplitudes, window)
        }
    }
  }
  let samples : FixedArray[Float] = FixedArray::make(length, 0.0)
  for i in 0..<length {
    samples[i] = mix[hop + i]
  }
  let (peak, limited) = if options.apply_peak_limit && meta.peak_limit > 0.0 {
    @dsp.apply_peak_limit(samples, meta.peak_limit)
  } else {
    let mut peak : Float = 0.0
    for sample in samples {
      let value = sample.abs()
      if value > peak {
        peak = value
      }
    }
    (peak, false)
  }
  let array : Array[Float] = []
  for sample in samples {
    array.push(sample)
  }
  let pcm = @pcm.Pcm::new(meta.sample_rate, 1, array) catch {
    _ => raise @ca_error.CodeAudioError::SelfCheckFailed("invalid decoded PCM")
  }
  let info = build_info(track)
  let warnings : Array[@ca_error.Diagnostic] = []
  if options.strict && warnings.length() > 0 {
    raise @ca_error.CodeAudioError::SelfCheckFailed(
      "strict mode rejected warnings",
    )
  }
  { pcm, report: { info, peak_before_limit: peak, limited, warnings, }, }
}

///|
fn extract_audio_payload(
  svg : String,
  max_bytes : Int32,
) -> String raise @ca_error.CodeAudioError {
  let start = match svg.find("<audio") {
    Some(index) => index
    None => raise @ca_error.CodeAudioError::MetadataNotFound
  }
  let end = match svg.find("</audio>") {
    Some(index) => index + 8
    None =>
      raise @ca_error.CodeAudioError::MalformedMetadata(
        "unterminated <audio> element",
      )
  }
  let payload = svg[start:end].to_owned()
  if payload.length() > max_bytes {
    raise @ca_error.CodeAudioError::MetadataTooLarge(payload.length())
  }
  payload
}

///|
fn parse_svg_root(
  svg : String,
) -> @xml.XmlElement raise @ca_error.CodeAudioError {
  try @xml.parse(svg) catch {
    @xml.XmlError::_ as err => {
      let (line, column) = err.position()
      raise @ca_error.CodeAudioError::MalformedMetadata(
        "line \{line}, column \{column}: \{err.message()}",
      )
    }
  } noraise {
    root => root
  }
}

///|
fn find_audio(
  root : @xml.XmlElement,
) -> @xml.XmlElement raise @ca_error.CodeAudioError {
  let tracks = root.find_all(audio_namespace, "audio")
  if tracks.length() == 1 {
    return tracks[0]
  }
  if tracks.length() > 1 {
    raise @ca_error.CodeAudioError::MalformedMetadata(
      "expected a single urn:audio-mdct <audio> element, found \{tracks.length()}",
    )
  }
  let metadata = root.find_all("http://www.w3.org/2000/svg", "metadata")
  for element in metadata {
    let text = element.text_content()
    if text.find("<audio") is Some(_) {
      let payload = extract_audio_payload(text, 8 * 1024 * 1024)
      let inner = parse_svg_root(payload)
      return find_audio(inner)
    }
  }
  raise @ca_error.CodeAudioError::MetadataNotFound
}

///|
pub fn decode_svg(
  svg : String,
  options~ : DecodeOptions = DecodeOptions::default(),
) -> @model.DecodedAudio raise @ca_error.CodeAudioError {
  let _ = extract_audio_payload(svg, options.max_metadata_bytes)
  let root = parse_svg_root(svg)
  let element = find_audio(root)
  let track = parse_audio_element(element)
  synthesize(track, options)
}

///|
pub fn decode_metadata(
  metadata : String,
  options~ : DecodeOptions = DecodeOptions::default(),
) -> @model.DecodedAudio raise @ca_error.CodeAudioError {
  let _ = extract_audio_payload(metadata, options.max_metadata_bytes)
  let root = parse_svg_root(metadata)
  let element = find_audio(root)
  let track = parse_audio_element(element)
  synthesize(track, options)
}

///|
pub fn probe_svg(
  svg : String,
  options~ : DecodeOptions = DecodeOptions::default(),
) -> @model.StreamInfo raise @ca_error.CodeAudioError {
  let _ = extract_audio_payload(svg, options.max_metadata_bytes)
  let root = parse_svg_root(svg)
  let element = find_audio(root)
  let track = parse_audio_element(element)
  build_info(track)
}
