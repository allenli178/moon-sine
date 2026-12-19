// q9 反量化律：â = sign(q) * 10^(g/20) * (|q| / 9)^2

///|
pub fn db_to_amplitude(db : Double) -> Double {
  @math.pow(10.0, db / 20.0)
}

///|
pub fn dequantize(code : Int32, gain_db : Int32) -> Double {
  if code == 0 {
    return 0.0
  }
  let sign = if code > 0 { 1.0 } else { -1.0 }
  let magnitude = code.abs().to_double() / 9.0
  sign * db_to_amplitude(gain_db.to_double()) * @math.pow(magnitude, 2.0)
}

///|
pub fn quantize(coefficient : Double, gain_db : Int32) -> Int32 {
  let amplitude = db_to_amplitude(gain_db.to_double())
  if amplitude == 0.0 {
    return 0
  }
  let normalized = coefficient.abs() / amplitude
  let code = (9.0 * normalized.sqrt()).round().to_int()
  let clamped = if code < 0 { 0 } else if code > 9 { 9 } else { code }
  if coefficient < 0.0 {
    -clamped
  } else {
    clamped
  }
}
