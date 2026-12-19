// 基于 FFT 的 MDCT / IMDCT，与 mdct.mbt 的朴素余弦路径等价（M = 2N）：
//   X[k] = Σ_{r<M} x[r]·cos(2π(k+0.5)(r + N/2 + 0.5)/M),  k < N
//   y[r] = Σ_{k<N} X[k]·cos(2π(k+0.5)(r + N/2 + 0.5)/M),  r < M
//
// 用半 bin 移位的 DFT 改写（θ_k = π(k+0.5)(N+1)/M）：
//   X[k] = Re{ e^{iθ_k} · Σ_r (x[r]·e^{iπr/M})·e^{i2πkr/M} }
//   y[r] = Re{ e^{iπr/M} · Σ_{k<N} (X[k]·e^{iθ_k})·e^{i2πkr/M} }
// 两者共用一个 M 点复数 FFT（正号核），只是前后旋转表互换。
//
// M = 2^bits · odd 用 odd 个交错子序列的长度 2^bits FFT 加一级合并完成；
// 允许的 hop 集合里 odd 只取 1/3/9，其它尺寸会退化成 odd = M 的通用
// 合并（仍然正确，只是没有加速）。

///|
/// 某个 hop 的 FFT-MDCT 计划：预计算旋转表、蝶形 twiddle 与位反转表，
/// 供 `forward` / `inverse` / `overlap_add_frame_fft` 共用。字段不对外暴露。
pub struct MdctPlan {
  hop : Int32
  size : Int32
  /// 长度 2^bits 的子块。
  block : Int32
  /// size / block，即交错子序列个数。
  odd : Int32
  /// block 的二进制位数。
  bits : Int32
  /// cos(2πi/size) 与 sin(2πi/size)，蝶形与合并共用。
  cos_table : FixedArray[Double]
  sin_table : FixedArray[Double]
  /// cos(πr/size) 与 sin(πr/size)：前旋转（分析）/ 后旋转（合成）。
  rot_cos : FixedArray[Double]
  rot_sin : FixedArray[Double]
  /// cos/sin(π(k+0.5)(hop+1)/size)：后旋转（分析）/ 前旋转（合成）。
  theta_cos : FixedArray[Double]
  theta_sin : FixedArray[Double]
  bitrev : FixedArray[Int32]
}

///|
fn reverse_bits(value : Int32, bits : Int32) -> Int32 {
  let mut out = 0
  let mut rest = value
  for _ in 0..<bits {
    out = (out << 1) | (rest & 1)
    rest = rest >> 1
  }
  out
}

///|
pub fn MdctPlan::new(hop : Int32) -> MdctPlan {
  let size = 2 * hop
  let mut block = 1
  let mut bits = 0
  while size % (block * 2) == 0 {
    block = block * 2
    bits = bits + 1
  }
  let odd = size / block
  let cos_table = FixedArray::make(size, 0.0)
  let sin_table = FixedArray::make(size, 0.0)
  let rot_cos = FixedArray::make(size, 0.0)
  let rot_sin = FixedArray::make(size, 0.0)
  let theta_cos = FixedArray::make(hop, 0.0)
  let theta_sin = FixedArray::make(hop, 0.0)
  let tau = 2.0 * @math.PI
  for i in 0..<size {
    let angle = tau * i.to_double() / size.to_double()
    cos_table[i] = @math.cos(angle)
    sin_table[i] = @math.sin(angle)
    let half_angle = angle / 2.0
    rot_cos[i] = @math.cos(half_angle)
    rot_sin[i] = @math.sin(half_angle)
  }
  for k in 0..<hop {
    let angle = @math.PI *
      (k.to_double() + 0.5) *
      (hop.to_double() + 1.0) /
      size.to_double()
    theta_cos[k] = @math.cos(angle)
    theta_sin[k] = @math.sin(angle)
  }
  let bitrev = FixedArray::make(block, 0)
  for i in 0..<block {
    bitrev[i] = reverse_bits(i, bits)
  }
  {
    hop,
    size,
    block,
    odd,
    bits,
    cos_table,
    sin_table,
    rot_cos,
    rot_sin,
    theta_cos,
    theta_sin,
    bitrev,
  }
}

///|
/// M 点 DFT（正号核）：out[k] = Σ_r in[r]·e^{i2πkr/M}，只写前 count 个输出。
/// 输入按 odd 个长度 block 的交错子序列重排（解交织与位反转合并成一次拷贝），
/// 子块内跑迭代基 2 蝶形，最后按 W_M^{s·k} 合并。
fn MdctPlan::run_fft(
  self : MdctPlan,
  in_re : FixedArray[Double],
  in_im : FixedArray[Double],
  out_re : FixedArray[Double],
  out_im : FixedArray[Double],
  count : Int32,
) -> Unit {
  let size = self.size
  let block = self.block
  let odd = self.odd
  let buf_re = FixedArray::make(size, 0.0)
  let buf_im = FixedArray::make(size, 0.0)
  for s in 0..<odd {
    let base = s * block
    for i in 0..<block {
      let source = odd * i + s
      let target = base + self.bitrev[i]
      buf_re[target] = in_re[source]
      buf_im[target] = in_im[source]
    }
  }
  let mut len = 2
  while len <= block {
    let half = len / 2
    let stride = size / len
    let mut start = 0
    while start < block {
      for j in 0..<half {
        let twiddle = j * stride
        let wr = self.cos_table[twiddle]
        let wi = self.sin_table[twiddle]
        for s in 0..<odd {
          let lower = s * block + start + j
          let upper = lower + half
          let lower_re = buf_re[lower]
          let lower_im = buf_im[lower]
          let upper_re = buf_re[upper]
          let upper_im = buf_im[upper]
          let term_re = wr * upper_re - wi * upper_im
          let term_im = wr * upper_im + wi * upper_re
          buf_re[lower] = lower_re + term_re
          buf_im[lower] = lower_im + term_im
          buf_re[upper] = lower_re - term_re
          buf_im[upper] = lower_im - term_im
        }
      }
      start = start + len
    }
    len = len * 2
  }
  for k in 0..<count {
    let phi = k % block
    let mut index = 0
    let mut sum_re = 0.0
    let mut sum_im = 0.0
    for s in 0..<odd {
      let wr = self.cos_table[index]
      let wi = self.sin_table[index]
      let value_re = buf_re[s * block + phi]
      let value_im = buf_im[s * block + phi]
      sum_re = sum_re + (wr * value_re - wi * value_im)
      sum_im = sum_im + (wr * value_im + wi * value_re)
      index = index + k
      if index >= size {
        index = index - size
      }
    }
    out_re[k] = sum_re
    out_im[k] = sum_im
  }
}

///|
/// 分析变换：2N 个时域样本 → N 个 MDCT bin（不含编码端的 2/N 缩放）。
pub fn MdctPlan::forward(
  self : MdctPlan,
  samples : FixedArray[Double],
) -> FixedArray[Double] {
  let size = self.size
  let hop = self.hop
  let in_re = FixedArray::make(size, 0.0)
  let in_im = FixedArray::make(size, 0.0)
  for r in 0..<size {
    let value = samples[r]
    in_re[r] = value * self.rot_cos[r]
    in_im[r] = value * self.rot_sin[r]
  }
  let y_re = FixedArray::make(hop, 0.0)
  let y_im = FixedArray::make(hop, 0.0)
  self.run_fft(in_re, in_im, y_re, y_im, hop)
  let spectrum = FixedArray::make(hop, 0.0)
  for k in 0..<hop {
    spectrum[k] = self.theta_cos[k] * y_re[k] - self.theta_sin[k] * y_im[k]
  }
  spectrum
}

///|
/// 合成变换：N 个 MDCT bin → 2N 个时域样本（未加窗）。
pub fn MdctPlan::inverse(
  self : MdctPlan,
  spectrum : FixedArray[Double],
) -> FixedArray[Double] {
  let size = self.size
  let in_re = FixedArray::make(size, 0.0)
  let in_im = FixedArray::make(size, 0.0)
  for k in 0..<self.hop {
    let value = spectrum[k]
    in_re[k] = value * self.theta_cos[k]
    in_im[k] = value * self.theta_sin[k]
  }
  let s_re = FixedArray::make(size, 0.0)
  let s_im = FixedArray::make(size, 0.0)
  self.run_fft(in_re, in_im, s_re, s_im, size)
  let frame = FixedArray::make(size, 0.0)
  for r in 0..<size {
    frame[r] = self.rot_cos[r] * s_re[r] - self.rot_sin[r] * s_im[r]
  }
  frame
}

///|
/// FFT 版 IMDCT + OLA：先合成整帧（含正弦窗），再逐样本回写 mix。
/// 每个样本每帧仍只做一次 f32 舍入，与 JS 的 `Math.fround` 语义一致。
pub fn overlap_add_frame_fft(
  mix : FixedArray[Float],
  offset : Int32,
  amplitudes : FixedArray[Double],
  plan : MdctPlan,
  window : FixedArray[Double],
) -> Unit {
  let frame = plan.inverse(amplitudes)
  for j in 0..<frame.length() {
    let index = offset + j
    mix[index] = Float::from_double(
      mix[index].to_double() + frame[j] * window[j],
    )
  }
}
