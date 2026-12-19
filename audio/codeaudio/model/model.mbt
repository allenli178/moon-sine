// CodeAudio 的规范化 IR 与解码报告。

///|
pub(all) struct Run {
  start : Int32
  coeffs : Array[Int32]
}

///|
pub(all) struct Row {
  frame : Int32
  gain_offset_db : Int32
  runs : Array[Run]
}

///|
pub(all) struct Segment {
  index : Int32
  gain_db : Int32
  rows : Array[Row]
}

///|
pub(all) struct NoiseKnot {
  frame : Int32
  db : Double
}

///|
pub(all) struct NoiseBand {
  lo : Int32
  hi : Int32
  knots : Array[NoiseKnot]
}

///|
pub(all) struct NoiseModel {
  bands : Array[NoiseBand]
}

///|
pub(all) struct StreamMeta {
  profile : @profile.Profile
  sample_rate : Int32
  hop : Int32
  samples : Int32
  noise_gain : Double
  peak_limit : Double
  mut segments : Array[Segment]
  mut noise : NoiseModel
}

///|
#derive(Debug)
pub(all) struct StreamInfo {
  profile : String
  sample_rate : Int32
  hop : Int32
  frames : Int32
  segments : Int32
  samples : Int32
  explicit_coefficients : Int32
  noise_bins : Int32
  band_edges_hz : Array[Int32]
}

///|
pub(all) struct DecodeReport {
  info : StreamInfo
  peak_before_limit : Float
  limited : Bool
  warnings : Array[@ca_error.Diagnostic]
}

///|
pub(all) struct DecodedAudio {
  pcm : @pcm.Pcm
  report : DecodeReport
}
