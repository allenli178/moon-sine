// CodeAudio profile 解析。语法与官方解码器（urn:audio-mdct）严格一致：
//   mdct-r<16000|24000>-h<hop>-q9-legacybg
// 官方允许的 hop 集合不是「2 的幂」，而是下面 10 个固定值。

///|
pub(all) enum NoiseMode {
  LegacyBg
  None
}

///|
pub(all) struct Profile {
  rate : Int32
  hop : Int32
  q_levels : Int32
  noise : NoiseMode
}

///|
pub let allowed_hops : Array[Int32] = [
  128, 192, 256, 384, 512, 576, 768, 1024, 1152, 1536,
]

///|
pub fn is_allowed_hop(hop : Int32) -> Bool {
  for candidate in allowed_hops {
    if candidate == hop {
      return true
    }
  }
  false
}

///|
pub fn is_allowed_rate(rate : Int32) -> Bool {
  rate == 16000 || rate == 24000
}

///|
/// 严格十进制解析：不接受空串、正号、前导零（"0" 本身除外）。
pub fn parse_decimal(text : String) -> Int32? {
  if text.length() == 0 {
    return None
  }
  let mut index = 0
  let mut negative = false
  if text[0] == '-' {
    negative = true
    index = 1
    if text.length() == 1 {
      return None
    }
  }
  let first_digit = text[index]
  if first_digit < '0' || first_digit > '9' {
    return None
  }
  if first_digit == '0' && text.length() > index + 1 {
    return None
  }
  let mut value = 0
  while index < text.length() {
    let ch = text[index]
    if ch < '0' || ch > '9' {
      return None
    }
    value = value * 10 + (ch.to_int() - '0'.to_int())
    index = index + 1
  }
  if negative {
    Some(-value)
  } else {
    Some(value)
  }
}

///|
pub fn Profile::parse(text : String) -> Profile raise @ca_error.CodeAudioError {
  let tokens : Array[StringView] = text.split("-").collect()
  if tokens.length() != 5 || tokens[0] != "mdct" {
    raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  let rate_token = tokens[1]
  let hop_token = tokens[2]
  let quant_token = tokens[3]
  if !rate_token.has_prefix("r") ||
    !hop_token.has_prefix("h") ||
    !quant_token.has_prefix("q") {
    raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  let rate = match parse_decimal(rate_token[1:].to_owned()) {
    Some(value) => value
    None => raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  let hop = match parse_decimal(hop_token[1:].to_owned()) {
    Some(value) => value
    None => raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  let quant = match parse_decimal(quant_token[1:].to_owned()) {
    Some(value) => value
    None => raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  if quant != 9 {
    raise @ca_error.CodeAudioError::UnsupportedQuantizer(quant)
  }
  if tokens[4] != "legacybg" {
    raise @ca_error.CodeAudioError::UnsupportedProfile(text)
  }
  if !is_allowed_rate(rate) {
    raise @ca_error.CodeAudioError::InvalidSampleRate(rate)
  }
  if !is_allowed_hop(hop) {
    raise @ca_error.CodeAudioError::InvalidHop(hop)
  }
  { rate, hop, q_levels: 9, noise: NoiseMode::LegacyBg, }
}

///|
pub fn Profile::to_string(self : Profile) -> String {
  let noise = match self.noise {
    LegacyBg => "legacybg"
    None => "none"
  }
  "mdct-r\{self.rate}-h\{self.hop}-q\{self.q_levels}-\{noise}"
}

///|
/// 官方解码器合成的帧数：ceil(samples / hop) + 1，多出的一帧用于尾部 OLA。
pub fn Profile::synthesis_frames(self : Profile, samples : Int32) -> Int32 {
  (samples + self.hop - 1) / self.hop + 1
}

///|
/// 元数据声明覆盖的帧数：ceil(samples / hop)。
pub fn Profile::declared_frames(self : Profile, samples : Int32) -> Int32 {
  (samples + self.hop - 1) / self.hop
}

///|
/// 11 个频带的 12 个 Hz 边界。
pub fn Profile::band_edges_hz(self : Profile) -> Array[Int32] {
  [0, 150, 300, 500, 800, 1200, 1800, 2500, 3500, 4700, 6200, self.rate / 2]
}

///|
/// band 边界到 bin 的映射，逐字复刻官方 JS：
///   edge = clamp(0, hop, ceil(hz * 2 * hop / rate - 0.5))
pub fn Profile::band_edges_bin(self : Profile) -> Array[Int32] {
  let edges : Array[Int32] = []
  for hz in self.band_edges_hz() {
    let raw = @math.ceil(
      hz.to_double() * 2.0 * self.hop.to_double() / self.rate.to_double() - 0.5,
    )
    let value = if raw < 0.0 {
      0
    } else if raw > self.hop.to_double() {
      self.hop
    } else {
      raw.to_int()
    }
    edges.push(value)
  }
  edges
}

///|
/// 返回第一个大于 `first` 的粗边界；用于 run 不跨边界的判定。
pub fn Profile::next_bin_edge(self : Profile, first : Int32) -> Int32 {
  let edges = [self.hop / 16, self.hop / 4, self.hop / 2, self.hop]
  for edge in edges {
    if edge > first {
      return edge
    }
  }
  self.hop
}
