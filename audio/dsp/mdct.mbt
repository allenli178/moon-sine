// O(N²) 余弦参考实现：与官方 JS 解码器逐位对齐（递推余弦 + 每步 f32 回写）。
// 生产路径已切到 fft.mbt 的 MdctPlan（O(N log N)，数值等价但求和顺序不同），
// 本文件保留下来用于白盒对拍与基准对照。
//
// IMDCT / OLA 的数值路径：
//   w[r] = sin(pi * (r + 0.5) / (2N))
//   basis[k][r] = w[r] * cos(pi * (k + 0.5) / N * (r + 0.5 + N/2))
// 余弦值按 JS 的递推方式生成（不是每点直接调用 cos），以对齐末位差异。

///|
pub fn sine_window(width : Int32) -> FixedArray[Double] {
  FixedArray::makei(width, r => {
    @math.sin(@math.PI * (r.to_double() + 0.5) / width.to_double())
  })
}

///|
pub fn mdct_basis(hop : Int32) -> Array[FixedArray[Double]] {
  let width = 2 * hop
  let window = sine_window(width)
  let bases : Array[FixedArray[Double]] = []
  for k in 0..<hop {
    let omega = @math.PI * (k.to_double() + 0.5) / hop.to_double()
    let step = 2.0 * @math.cos(omega)
    let mut current = @math.cos(omega * (0.5 + hop.to_double() / 2.0))
    let mut next = @math.cos(omega * (1.5 + hop.to_double() / 2.0))
    let basis = FixedArray::make(width, 0.0)
    for j in 0..<width {
      let value = current * window[j]
      let later = step * next - current
      current = next
      next = later
      basis[j] = value
    }
    bases.push(basis)
  }
  bases
}

///|
/// 把一帧的加权余弦叠加进 mix。每个样本都显式回到 f32，复刻 JS 的
/// `mix[i] = Math.fround(mix[i] + amplitude * basis[j])`。
pub fn overlap_add_frame(
  mix : FixedArray[Float],
  offset : Int32,
  amplitudes : FixedArray[Double],
  basis : Array[FixedArray[Double]],
) -> Unit {
  let hop = amplitudes.length()
  let width = 2 * hop
  for k in 0..<hop {
    let amplitude = amplitudes[k]
    if amplitude == 0.0 {
      continue
    }
    let taps = basis[k]
    for j in 0..<width {
      let index = offset + j
      mix[index] = Float::from_double(
        mix[index].to_double() + amplitude * taps[j],
      )
    }
  }
}

///|
/// 与 overlap_add_frame 数值路径完全相同，但按帧即时生成每个 k 的余弦 taps，
/// 只保留 O(hop) 内存；用于 hop > 1024 以控制峰值内存。
pub fn overlap_add_frame_streaming(
  mix : FixedArray[Float],
  offset : Int32,
  amplitudes : FixedArray[Double],
  window : FixedArray[Double],
) -> Unit {
  let hop = amplitudes.length()
  let width = 2 * hop
  for k in 0..<hop {
    let amplitude = amplitudes[k]
    if amplitude == 0.0 {
      continue
    }
    let omega = @math.PI * (k.to_double() + 0.5) / hop.to_double()
    let step = 2.0 * @math.cos(omega)
    let mut current = @math.cos(omega * (0.5 + hop.to_double() / 2.0))
    let mut next = @math.cos(omega * (1.5 + hop.to_double() / 2.0))
    for j in 0..<width {
      let tap = current * window[j]
      let later = step * next - current
      current = next
      next = later
      let index = offset + j
      mix[index] = Float::from_double(mix[index].to_double() + amplitude * tap)
    }
  }
}

///|
/// 峰值限幅：peak 超过 threshold 时整体缩放；返回 (限幅前峰值, 是否限幅)。
pub fn apply_peak_limit(
  samples : FixedArray[Float],
  threshold : Double,
) -> (Float, Bool) {
  let mut peak : Float = 0.0
  for sample in samples {
    let value = sample.abs()
    if value > peak {
      peak = value
    }
  }
  if threshold > 0.0 && peak.to_double() > threshold {
    let scale = threshold / peak.to_double()
    for i in 0..<samples.length() {
      samples[i] = Float::from_double(samples[i].to_double() * scale)
    }
    (peak, true)
  } else {
    (peak, false)
  }
}
