// 编码端序列化辅助：时间戳与十进制格式化。
// 解码器只接受 hop 网格上的有限小数时间戳（最多 7 位小数），因此这里用
// 整数运算精确格式化；无法精确表示时直接拒绝编码。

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
/// 计算 `hop/rate` 的十进制小数位数；不可精确表示或超过 7 位时报错。
fn time_digits(
  hop : Int32,
  rate : Int32,
) -> Int32 raise @ca_error.CodeAudioError {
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
    raise @ca_error.CodeAudioError::UnsupportedProfile(
      "hop \{hop} at rate \{rate} has no finite decimal timestamp",
    )
  }
  let digits = if twos > fives { twos } else { fives }
  if digits > 7 {
    raise @ca_error.CodeAudioError::UnsupportedProfile(
      "hop \{hop} at rate \{rate} needs \{digits} fractional digits (max 7)",
    )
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
/// duration 不在 hop 网格上，用 9 位小数四舍五入；误差远小于解码器 0.002 的容差。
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
