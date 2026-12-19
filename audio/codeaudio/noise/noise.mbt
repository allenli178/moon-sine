// legacybg 噪声：xorshift32，种子 73421。
// 逐字复刻官方 JS 的 32-bit 位运算与 [−1, 1) 映射。

///|
pub let default_seed : UInt32 = 73421

///|
pub(all) struct NoiseGen {
  mut state : UInt32
}

///|
pub fn NoiseGen::new(seed~ : UInt32 = 73421) -> NoiseGen {
  { state: seed, }
}

///|
pub fn NoiseGen::next(self : NoiseGen) -> Double {
  self.state = self.state ^ (self.state << 13)
  self.state = self.state ^ (self.state >> 17)
  self.state = self.state ^ (self.state << 5)
  self.state.to_double() / 2147483648.0 - 1.0
}

///|
/// 噪声包络幅度：gain <= -100 dB 视为静音；否则 noiseGain * 10^(dB/20) * sqrt(3)。
pub fn noise_amplitude(noise_gain : Double, db : Double) -> Double {
  if db <= -100.0 {
    0.0
  } else {
    noise_gain * @math.pow(10.0, db / 20.0) * 3.0.sqrt()
  }
}
