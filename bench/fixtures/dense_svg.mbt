// 最坏情况夹具：hop=512、每帧 512 个非零系数（q9 反量化 + IMDCT 全量非零）。
// 直接按 urn:audio-mdct 规格生成内联 <audio>，不经过编码器，保证 bin 密度可控。

///|
let dense_gain_db : Int32 = -24

///|
/// 每个 band 的 Hz 边界，与 profile.band_edges_hz 一致。
fn band_edges_hz(rate : Int32) -> Array[Int32] {
  [0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, rate / 2]
}

///|
pub fn band_edges_bin(rate : Int32, hop : Int32) -> Array[Int32] {
  let edges : Array[Int32] = []
  for hz in band_edges_hz(rate) {
    let raw = @math.ceil(
      hz.to_double() * 2.0 * hop.to_double() / rate.to_double() - 0.5,
    )
    let value = if raw < 0.0 {
      0
    } else if raw > hop.to_double() {
      hop
    } else {
      raw.to_int()
    }
    edges.push(value)
  }
  edges
}

///|
fn gcd_int(a : Int64, b : Int64) -> Int64 {
  let mut x = if a < 0L { -a } else { a }
  let mut y = if b < 0L { -b } else { b }
  while y != 0L {
    let remainder = x % y
    x = y
    y = remainder
  }
  x
}

///|
/// 计算 hop/rate 的有限十进制位数；与编码器的 time_digits 同一规则。
fn time_digits(hop : Int32, rate : Int32) -> Int32 {
  let divisor = gcd_int(hop.to_int64(), rate.to_int64())
  let mut denominator = rate.to_int64() / divisor
  let mut twos = 0
  while denominator % 2L == 0L {
    denominator = denominator / 2L
    twos = twos + 1
  }
  let mut fives = 0
  while denominator % 5L == 0L {
    denominator = denominator / 5L
    fives = fives + 1
  }
  if denominator != 1L {
    abort("bench dense: hop/rate has no finite decimal timestamp")
  }
  let digits = if twos > fives { twos } else { fives }
  if digits > 7 {
    abort("bench dense: hop/rate needs more than 7 fractional digits")
  }
  digits
}

///|
fn pad_fraction(value : Int64, digits : Int32) -> String {
  let mut text = "\{value}"
  while text.length() < digits {
    text = "0" + text
  }
  while text.length() > 0 && text[text.length() - 1] == '0' {
    text = text[0:text.length() - 1].to_owned()
  }
  text
}

///|
fn format_time(
  frame : Int32,
  hop : Int32,
  rate : Int32,
  digits : Int32,
) -> String {
  if frame == 0 {
    return "0s"
  }
  let numerator = frame.to_int64() * hop.to_int64()
  let denominator = rate.to_int64()
  let divisor = gcd_int(numerator, denominator)
  let mut factor = 1L
  for _ in 0..<digits {
    factor = factor * 10L
  }
  let scaled = numerator / divisor * factor / (denominator / divisor)
  let whole = scaled / factor
  let fraction = scaled % factor
  if fraction == 0L {
    "\{whole}s"
  } else {
    "\{whole}.\{pad_fraction(fraction, digits)}s"
  }
}

///|
fn format_duration(samples : Int32, rate : Int32) -> String {
  let scale = 1_000_000_000L
  let divisor = rate.to_int64()
  let scaled = (samples.to_int64() * scale + divisor / 2L) / divisor
  let whole = scaled / scale
  let fraction = scaled % scale
  if fraction == 0L {
    "\{whole}s"
  } else {
    "\{whole}.\{pad_fraction(fraction, 9)}s"
  }
}

///|
/// 覆盖 0..hop-1 的完整 run 划分：每段不超过 16 个系数，且不跨
/// hop/16、hop/4、hop/2、hop 粗边界。
fn dense_runs(hop : Int32) -> Array[(Int32, Int32)] {
  let edges = [hop / 16, hop / 4, hop / 2, hop]
  let runs : Array[(Int32, Int32)] = []
  let mut first = 0
  while first < hop {
    let mut edge = hop
    for candidate in edges {
      if candidate > first {
        edge = candidate
        break
      }
    }
    let length = if edge - first > 16 { 16 } else { edge - first }
    runs.push((first, length))
    first = first + length
  }
  runs
}

///|
fn write_bins(builder : StringBuilder, runs : Array[(Int32, Int32)]) -> Unit {
  for index in 0..<runs.length() {
    if index > 0 {
      builder.write_string(" ")
    }
    let (first, length) = runs[index]
    builder.write_string("\{first}:")
    for offset in 0..<length {
      if offset > 0 {
        builder.write_string(",")
      }
      // 正负交替，覆盖两种符号分支。
      let code = if (first + offset) % 2 == 0 { 9 } else { -9 }
      builder.write_string("\{code}")
    }
  }
}

///|
/// 生成一帧全非零的 CodeAudio SVG（内联 <audio>，官方命名空间）。
/// `samples` 必须满足 1..1_440_000；hop 必须是 profile 允许值。
pub fn dense_svg(sample_rate : Int32, hop : Int32, samples : Int32) -> String {
  let profile = "mdct-r\{sample_rate}-h\{hop}-q9-legacybg"
  let frame_count = (samples + hop - 1) / hop + 1
  let digits = time_digits(hop, sample_rate)
  let runs = dense_runs(hop)
  let edges = band_edges_bin(sample_rate, hop)
  let last = format_time(frame_count - 1, hop, sample_rate, digits)
  let builder = StringBuilder()
  builder.write_string("<svg xmlns=\"http://www.w3.org/2000/svg\">")
  builder.write_string("<audio xmlns=\"urn:audio-mdct\" profile=\"\{profile}\"")
  builder.write_string(" rate=\"\{sample_rate}\" samples=\"\{samples}\"")
  builder.write_string(" duration=\"\{format_duration(samples, sample_rate)}\"")
  builder.write_string(" noiseGain=\"0.5\" peak=\"0\">")
  builder.write_string("<g id=\"mdct-main\">")
  let mut start = 0
  while start < frame_count {
    let end = if start + 16 < frame_count { start + 16 } else { frame_count }
    builder.write_string(
      "<g at=\"\{format_time(start, hop, sample_rate, digits)}\"",
    )
    builder.write_string(" gainDb=\"\{dense_gain_db}\">")
    for frame in start..<end {
      builder.write_string("<cosine at=\"")
      builder.write_string(format_time(frame, hop, sample_rate, digits))
      builder.write_string("\" gainOffsetDb=\"0\" bins=\"")
      write_bins(builder, runs)
      builder.write_string("\"/>")
    }
    builder.write_string("</g>")
    start = start + 16
  }
  builder.write_string("</g>")
  builder.write_string("<g id=\"stochastic-background\">")
  for band in 0..<11 {
    builder.write_string(
      "<band lo=\"\{edges[band]}\" hi=\"\{edges[band + 1]}\"",
    )
    builder.write_string(" knots=\"0s:-120 \{last}:-120\"/>")
  }
  builder.write_string("</g>")
  builder.write_string("</audio></svg>")
  builder.to_string()
}
